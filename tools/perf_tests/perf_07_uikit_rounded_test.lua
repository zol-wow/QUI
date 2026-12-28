-- tools/perf_tests/perf_07_uikit_rounded_test.lua
-- Regression & performance test suite for Handoff 07:
--   1. UIKit.CreateRoundedSurface does NOT attach OnUpdate by default
--   2. Event-driven refresh (OnShow, OnSizeChanged, scale refresh, RefreshRoundedSurfaces)
--      preserves physical pixel snapping across UI scales
--   3. SmoothScroll shares static script handlers (zero per-controller closures),
--      parks hidden with OnUpdate cleared when idle, skips rounded refreshes
--      during mid-scroll ticks, and refreshes scroll-child surfaces once on landing
--      and scrollbar drag end
--   4. Redundant C-API write guards in Refresh(), SetColors(), SetBorderColor(),
--      SetVertexColor(), SetAlpha(), and cache coherence with UpdateBorderLines
--   5. Opt-in trackPosition = true preserves all movement/pixel-snap/secret/restricted
--      invariants cleanly
--   6. AnimateValue / CancelValueAnimation park animationDriver hidden when idle,
--      reuse state tables without per-cycle allocations, and handle re-entrant
--      cancel/retarget/chaining safely
--
-- Run: luajit tools/perf_tests/perf_07_uikit_rounded_test.lua
-- luacheck: globals CreateFrame GetCursorPosition IsMouseButtonDown issecretvalue QUI C_Timer

local failures = 0
local function check(name, ok, detail)
    if ok then
        print(("  ok  %s"):format(name))
    else
        failures = failures + 1
        print(("FAIL  %s  %s"):format(name, detail or ""))
    end
end

local function near(a, b, eps)
    return type(a) == "number" and type(b) == "number" and math.abs(a - b) < (eps or 1e-5)
end

---------------------------------------------------------------------------
-- 1. Build harness with real core/safecall.lua + core/uikit.lua
---------------------------------------------------------------------------
local Secrets = dofile("tests/helpers/secret_sentinel.lua")
local restoreSecret = Secrets.InstallSecretStub()
local env = dofile("tests/helpers/character_chrome_harness.lua").Build()
local queuedTimers = {}
local origCTimer = _G.C_Timer
_G.C_Timer = {
    After = function(delay, fn)
        queuedTimers[#queuedTimers + 1] = { delay = delay, fn = fn }
    end,
}
local function FlushTimers()
    local batch = queuedTimers
    queuedTimers = {}
    for i = 1, #batch do
        batch[i].fn()
    end
    return #batch
end
env.ns.Helpers.IsSecretValue = issecretvalue
assert(Secrets.LoadInstrumented("core/uikit.lua"))("QUI", env.ns)

local UIKit = env.ns.UIKit
local SkinBase = env.ns.SkinBase

local px = 1
env.core.GetPixelSize = function() return px end
env.core.Pixels = function(_, v) return v * px end

local function InstrumentTexturePoints(surface)
    for _, regions in ipairs({ surface.fill, surface.border }) do
        for _, texture in pairs(regions) do
            texture.SetPoint = function(self, point, ...)
                for idx, existing in ipairs(self.points) do
                    if existing[1] == point then
                        self.points[idx] = { point, ... }
                        return
                    end
                end
                self.points[#self.points + 1] = { point, ... }
            end
        end
    end
end

local function AssertPixelSnapped(frame, surface, left, bottom, scalePx, label)
    for _, regions in ipairs({ surface.fill, surface.border }) do
        for _, texture in pairs(regions) do
            for _, point in ipairs(texture.points) do
                local anchor, x, y = point[1], point[4], point[5]
                local absX = (left + (anchor:find("RIGHT") and frame:GetWidth() or 0) + x) / scalePx
                local absY = (bottom + (anchor:find("TOP") and frame:GetHeight() or 0) + y) / scalePx
                if math.abs(absX - math.floor(absX + 0.5)) >= 1e-5 or math.abs(absY - math.floor(absY + 0.5)) >= 1e-5 then
                    check(label, false, ("unaligned (%s): absX=%.6f absY=%.6f px=%.6f"):format(anchor, absX, absY, scalePx))
                    return
                end
            end
        end
    end
    check(label, surface.border.left.width == scalePx and surface.border.top.height == scalePx,
        ("stroke mismatch: w=%s h=%s px=%s"):format(tostring(surface.border.left.width), tostring(surface.border.top.height), tostring(scalePx)))
end

---------------------------------------------------------------------------
-- 2. Default CreateRoundedSurface attaches NO OnUpdate hook
---------------------------------------------------------------------------
do
    local frame = env.NewFrame("Frame")
    frame:SetSize(200, 120)
    local left, bottom = 100.2, 200.7
    frame.GetLeft = function() return left end
    frame.GetBottom = function() return bottom end

    local surface = UIKit.CreateRoundedSurface(frame, { radius = 8, bgColor = { 0.1, 0.2, 0.3, 0.9 } })
    InstrumentTexturePoints(surface)

    check("default CreateRoundedSurface attaches NO OnUpdate hook", frame.hooks.OnUpdate == nil)
    check("default CreateRoundedSurface keeps OnSizeChanged hook",
        frame.hooks.OnSizeChanged ~= nil and #frame.hooks.OnSizeChanged == 1)
    check("default CreateRoundedSurface keeps OnShow hook",
        frame.hooks.OnShow ~= nil and #frame.hooks.OnShow == 1)
    AssertPixelSnapped(frame, surface, left, bottom, px, "initial CreateRoundedSurface snaps to physical pixels")

    -- Re-applying without trackPosition still attaches no OnUpdate
    local reused = UIKit.CreateRoundedSurface(frame, { radius = 10 })
    check("re-applying CreateRoundedSurface reuses surface with no OnUpdate",
        reused == surface and frame.hooks.OnUpdate == nil and surface.resolvedRadius == 10)

    -- SkinBase.ApplyChromeBackdrop also attaches NO OnUpdate by default
    local chromeFrame = env.NewFrame("Frame")
    chromeFrame:SetSize(80, 40)
    SkinBase.ApplyChromeBackdrop(chromeFrame, { radius = 6, withBackground = true })
    check("SkinBase.ApplyChromeBackdrop attaches NO OnUpdate hook by default",
        chromeFrame._quiRoundedSurface ~= nil and chromeFrame.hooks.OnUpdate == nil)

    -- CreateButton / CreateTabButton rounded variants attach NO OnUpdate
    local btn = UIKit.CreateButton(env.NewFrame("Frame"), { radius = 5, text = "Click" })
    check("CreateButton(radius) attaches NO OnUpdate hook",
        btn._quiRoundedSurface ~= nil and btn.hooks.OnUpdate == nil)
    local tab = UIKit.CreateTabButton(env.NewFrame("Frame"), { radius = 5, label = "Tab" })
    check("CreateTabButton attaches NO OnUpdate hook",
        tab._quiRoundedSurface ~= nil and tab.hooks.OnUpdate == nil)

    -- Event-driven refreshes: OnShow, OnSizeChanged, scale refresh across 1080p/1440p/4K scales
    for _, scalePx in ipairs({ 0.5333333, 0.64, 0.741659224, 1.0, 1.25, 2.0 }) do
        px = scalePx
        left, bottom = 123.37, 456.83
        UIKit.RefreshScaleBoundWidgets()
        AssertPixelSnapped(frame, surface, left, bottom, scalePx, ("scale refresh snaps at px=%.4f"):format(scalePx))
    end

    px = 1
    left, bottom = 50.4, 90.6
    frame:Hide()
    frame:Show()
    AssertPixelSnapped(frame, surface, left, bottom, px, "OnShow refreshes pixel alignment after move while hidden")

    frame:SetSize(160.3, 80.7)
    frame:Fire("OnSizeChanged")
    AssertPixelSnapped(frame, surface, left, bottom, px, "OnSizeChanged refreshes pixel alignment after resize")
end

---------------------------------------------------------------------------
-- 3. UIKit.RefreshRoundedSurfaces subtree refresh (window drag-stop / resize-end)
---------------------------------------------------------------------------
do
    px = 1
    local root = env.NewFrame("Frame")
    local rootLeft, rootBottom = 10.2, 20.8
    root:SetSize(300, 200)
    root.GetLeft = function() return rootLeft end
    root.GetBottom = function() return rootBottom end
    local rootSurface = UIKit.CreateRoundedSurface(root, { radius = 12 })
    InstrumentTexturePoints(rootSurface)

    local visibleChild = env.NewFrame("Frame", nil, root)
    local childLeft, childBottom = 30.3, 40.7
    visibleChild:SetSize(100, 60)
    visibleChild.GetLeft = function() return childLeft end
    visibleChild.GetBottom = function() return childBottom end
    local childSurface = UIKit.CreateRoundedSurface(visibleChild, { radius = 8 })
    InstrumentTexturePoints(childSurface)

    local hiddenChild = env.NewFrame("Frame", nil, root)
    hiddenChild:SetSize(100, 60)
    local hiddenSurface = UIKit.CreateRoundedSurface(hiddenChild, { radius = 8 })
    local hiddenRefreshes = 0
    local origHiddenRefresh = hiddenSurface.Refresh
    hiddenSurface.Refresh = function(self)
        hiddenRefreshes = hiddenRefreshes + 1
        return origHiddenRefresh(self)
    end
    hiddenChild:Hide()

    local forbiddenChild = env.NewFrame("Frame", nil, root)
    forbiddenChild:SetSize(100, 60)
    local forbiddenSurface = UIKit.CreateRoundedSurface(forbiddenChild, { radius = 8 })
    local forbiddenRefreshes = 0
    local origForbiddenRefresh = forbiddenSurface.Refresh
    forbiddenSurface.Refresh = function(self)
        forbiddenRefreshes = forbiddenRefreshes + 1
        return origForbiddenRefresh(self)
    end
    forbiddenChild.IsForbidden = function() return true end

    -- Simulate drag to fractional screen coordinates
    rootLeft, rootBottom = 77.35, 144.65
    childLeft, childBottom = 97.45, 164.55
    UIKit.RefreshRoundedSurfaces(root)
    AssertPixelSnapped(root, rootSurface, rootLeft, rootBottom, px, "RefreshRoundedSurfaces snaps root after drag")
    AssertPixelSnapped(visibleChild, childSurface, childLeft, childBottom, px, "RefreshRoundedSurfaces snaps visible descendants")
    check("RefreshRoundedSurfaces skips hidden subtrees", hiddenRefreshes == 0)
    check("RefreshRoundedSurfaces skips forbidden frames", forbiddenRefreshes == 0)

    -- Secret & invalid inputs to RefreshRoundedSurfaces & RefreshScrollChildRoundedSurfaces must never throw
    local secRootOk = pcall(UIKit.RefreshRoundedSurfaces, Secrets.MakeSecretSentinel())
    local numRootOk = pcall(UIKit.RefreshRoundedSurfaces, 42)
    check("RefreshRoundedSurfaces safely ignores secret and non-table roots", secRootOk and numRootOk)

    local secForbFrame = env.NewFrame("Frame")
    secForbFrame.IsForbidden = function() return Secrets.MakeSecretSentinel() end
    local secShownFrame = env.NewFrame("Frame")
    secShownFrame.IsShown = function() return Secrets.MakeSecretSentinel() end
    local secChildHost = env.NewFrame("Frame")
    secChildHost.GetChildren = function() return Secrets.MakeSecretSentinel(), visibleChild end
    local throwChildHost = env.NewFrame("Frame")
    throwChildHost.GetChildren = function() error("protected hierarchy") end
    local okSecForb = pcall(UIKit.RefreshRoundedSurfaces, secForbFrame)
    local okSecShown = pcall(UIKit.RefreshRoundedSurfaces, secShownFrame)
    local okSecChild = pcall(UIKit.RefreshRoundedSurfaces, secChildHost)
    local okThrowChild = pcall(UIKit.RefreshRoundedSurfaces, throwChildHost)
    check("RefreshRoundedSurfaces handles secret IsForbidden/IsShown/child and throwing GetChildren",
        okSecForb and okSecShown and okSecChild and okThrowChild)

    -- ScheduleRefreshRoundedSurfaces coalesces multiple requests onto one C_Timer.After(0)
    FlushTimers()
    local coalRefreshes = 0
    local origRootRefresh = rootSurface.Refresh
    rootSurface.Refresh = function(self) coalRefreshes = coalRefreshes + 1; return origRootRefresh(self) end
    UIKit.ScheduleRefreshRoundedSurfaces(root)
    UIKit.ScheduleRefreshRoundedSurfaces(root)
    check("ScheduleRefreshRoundedSurfaces coalesces duplicate requests into 1 timer",
        #queuedTimers == 1 and queuedTimers[1].delay == 0 and coalRefreshes == 0)
    FlushTimers()
    check("ScheduleRefreshRoundedSurfaces flushes root once when timer fires", coalRefreshes == 1)
    rootSurface.Refresh = origRootRefresh

    -- CreateButton with radius schedules a post-anchor refresh
    FlushTimers()
    local btnPost = UIKit.CreateButton(env.NewFrame("Frame"), { radius = 5, text = "PostAnchor" })
    check("CreateButton(radius) schedules coalesced post-anchor rounded refresh",
        btnPost._quiRoundedSurface ~= nil and #queuedTimers == 1)
    FlushTimers()
end

---------------------------------------------------------------------------
-- 4. Redundant C-API write elimination (Refresh + color/alpha caching)
---------------------------------------------------------------------------
do
    px = 1
    local frame = env.NewFrame("Frame")
    frame:SetSize(100, 80)
    local left, bottom = 100.2, 200.7
    frame.GetLeft = function() return left end
    frame.GetBottom = function() return bottom end

    local surface = UIKit.CreateRoundedSurface(frame, {
        radius = 6,
        borderPixels = 1,
        bgColor = { 0.1, 0.2, 0.3, 0.8 },
        borderColor = { 0.4, 0.5, 0.6, 0.9 },
    })

    local counts = { point = 0, clear = 0, size = 0, width = 0, height = 0, uv = 0, color = 0, alpha = 0 }
    local function ResetCounts()
        for k in pairs(counts) do counts[k] = 0 end
    end
    local function WrapAll(surf)
        for _, regions in ipairs({ surf.fill, surf.border }) do
            for _, tex in pairs(regions) do
                local origPoint = tex.SetPoint
                local origClear = tex.ClearAllPoints
                local origSize = tex.SetSize
                local origWidth = tex.SetWidth
                local origHeight = tex.SetHeight
                local origUV = tex.SetTexCoord
                local origColor = tex.SetVertexColor
                local origAlpha = tex.SetAlpha
                tex.SetPoint = function(self, ...) counts.point = counts.point + 1; return origPoint(self, ...) end
                tex.ClearAllPoints = function(self) counts.clear = counts.clear + 1; return origClear(self) end
                tex.SetSize = function(self, ...) counts.size = counts.size + 1; return origSize(self, ...) end
                tex.SetWidth = function(self, ...) counts.width = counts.width + 1; return origWidth(self, ...) end
                tex.SetHeight = function(self, ...) counts.height = counts.height + 1; return origHeight(self, ...) end
                tex.SetTexCoord = function(self, ...) counts.uv = counts.uv + 1; return origUV(self, ...) end
                tex.SetVertexColor = function(self, ...) counts.color = counts.color + 1; return origColor(self, ...) end
                tex.SetAlpha = function(self, ...) counts.alpha = counts.alpha + 1; return origAlpha(self, ...) end
            end
        end
    end
    WrapAll(surface)

    -- Stationary Refresh is a total no-op
    ResetCounts()
    surface:Refresh()
    check("stationary Refresh performs zero C-API geometry mutations",
        counts.point == 0 and counts.clear == 0 and counts.size == 0 and counts.width == 0 and counts.height == 0 and counts.uv == 0)

    -- Whole-pixel movement (e.g. pixel-snapped scroll) is a total no-op
    left, bottom = left + 12, bottom - 37
    ResetCounts()
    surface:Refresh()
    check("whole-pixel movement performs zero C-API geometry mutations",
        counts.point == 0 and counts.clear == 0 and counts.uv == 0)

    -- Tiny float-noise drift (< 1e-7) is a total no-op
    left, bottom = left + 1e-12, bottom - 1e-12
    ResetCounts()
    surface:Refresh()
    check("sub-1e-7 floating-point drift performs zero C-API mutations", counts.point == 0)

    -- Resize that keeps radius/stroke/px skips SetSize/SetWidth/SetHeight/SetTexCoord
    frame:SetSize(140, 95)
    ResetCounts()
    frame:Fire("OnSizeChanged")
    check("resize with unchanged radius/stroke/px skips SetTexCoord/SetSize/SetWidth/SetHeight",
        counts.clear > 0 and counts.point > 0 and counts.uv == 0 and counts.size == 0 and counts.width == 0 and counts.height == 0,
        ("uv=%d size=%d w=%d h=%d"):format(counts.uv, counts.size, counts.width, counts.height))

    -- Repeated identical SetColors / SetAlpha are no-ops
    ResetCounts()
    surface:SetColors({ 0.4, 0.5, 0.6, 0.9 }, { 0.1, 0.2, 0.3, 0.8 })
    surface.background:SetAlpha(1)
    check("identical SetColors and SetAlpha perform zero C-API writes",
        counts.color == 0 and counts.alpha == 0, ("color=%d alpha=%d"):format(counts.color, counts.alpha))

    -- Cache coherence with UIKit.UpdateBorderLines
    ResetCounts()
    UIKit.UpdateBorderLines(frame, 1, 1, 0, 0, 1, false)
    check("UpdateBorderLines updates border textures", counts.color == 8)
    ResetCounts()
    UIKit.UpdateBorderLines(frame, 1, 1, 0, 0, 1, false)
    check("repeated identical UpdateBorderLines is a no-op", counts.color == 0)
    ResetCounts()
    surface:SetColors({ 0.4, 0.5, 0.6, 0.9 }, { 0.1, 0.2, 0.3, 0.8 })
    check("SetColors after UpdateBorderLines restores border color (cache stayed coherent)",
        counts.color == 8, ("color=%d"):format(counts.color))

    -- Secret color & alpha values pass through without throwing and invalidate caches
    local okSecAlpha = pcall(surface.background.SetAlpha, surface.background, Secrets.MakeSecretSentinel())
    local okSecBg = pcall(surface.background.SetVertexColor, surface.background, 0.1, 0.2, 0.3, Secrets.MakeSecretSentinel())
    local okSecBd = pcall(surface.SetBorderColor, surface, Secrets.MakeSecretSentinel(), 0.5, 0.6, 0.9)
    local okSecColors = pcall(surface.SetColors, surface, Secrets.MakeSecretSentinel(), Secrets.MakeSecretSentinel())
    check("SetAlpha/SetVertexColor/SetBorderColor/SetColors accept secret values without throwing",
        okSecAlpha and okSecBg and okSecBd and okSecColors)
    ResetCounts()
    surface.background:SetAlpha(1)
    surface:SetColors({ 0.4, 0.5, 0.6, 0.9 }, { 0.1, 0.2, 0.3, 0.8 })
    check("secret write invalidates cache so subsequent non-secret write re-applies cleanly",
        counts.alpha == 7 and counts.color == 15, ("alpha=%d color=%d"):format(counts.alpha, counts.color))
end

---------------------------------------------------------------------------
-- 5. SmoothScroll: shared closures, idle parking, landing-only surface refresh
---------------------------------------------------------------------------
do
    px = 1
    local sf1 = env.NewFrame("ScrollFrame")
    sf1.range = 600
    sf1:SetSize(300, 200)
    local child1 = env.NewFrame("Frame", nil, sf1)
    sf1:SetScrollChild(child1)

    local card = env.NewFrame("Frame", nil, child1)
    card:SetSize(280, 60)
    local cardLeft, cardBottom = 20, 100
    card.GetLeft = function() return cardLeft end
    card.GetBottom = function() return cardBottom end
    local cardSurface = UIKit.CreateRoundedSurface(card, { radius = 8 })
    local cardRefreshes = 0
    local origCardRefresh = cardSurface.Refresh
    cardSurface.Refresh = function(self)
        cardRefreshes = cardRefreshes + 1
        return origCardRefresh(self)
    end

    local ctl1 = UIKit.AttachSmoothScroll(sf1, { step = 60 })
    local sf2 = env.NewFrame("ScrollFrame")
    sf2.range = 600
    local ctl2 = UIKit.AttachSmoothScroll(sf2, { step = 60 })

    check("AttachSmoothScroll shares one OnUpdate tick handler across controllers",
        ctl1.driver:GetScript("OnUpdate") ~= nil
        and ctl1.driver:GetScript("OnUpdate") == ctl2.driver:GetScript("OnUpdate"))
    check("AttachSmoothScroll shares one OnMouseWheel handler across scroll frames",
        sf1:GetScript("OnMouseWheel") == sf2:GetScript("OnMouseWheel"))
    check("AttachSmoothScroll shares OnHide and OnScrollRangeChanged hooks",
        sf1.hooks.OnHide[1] == sf2.hooks.OnHide[1]
        and sf1.hooks.OnScrollRangeChanged[1] == sf2.hooks.OnScrollRangeChanged[1])

    -- Scroll via wheel: mid-scroll frames must NOT refresh cardSurface; landing refreshes ONCE
    local tickFn = ctl1.driver:GetScript("OnUpdate")
    sf1:Fire("OnMouseWheel", -1)
    check("smooth scroll starts with driver shown and same shared tick fn",
        ctl1.driver:IsShown() and ctl1.driver:GetScript("OnUpdate") == tickFn)

    local midTicks = 0
    local refreshedMidFlight = false
    for _ = 1, 200 do
        if not ctl1.driver:IsShown() then break end
        cardBottom = 100 + sf1:GetVerticalScroll()
        local before = cardRefreshes
        ctl1.driver:GetScript("OnUpdate")(ctl1.driver, 1 / 60)
        if ctl1:IsAnimating() then
            midTicks = midTicks + 1
            if cardRefreshes ~= before then refreshedMidFlight = true end
        end
    end
    check("smooth scroll took multiple intermediate ticks", midTicks >= 3, tostring(midTicks))
    check("intermediate scroll ticks perform ZERO rounded-surface refreshes", not refreshedMidFlight)
    check("smooth scroll landing triggers exactly ONE rounded-surface refresh",
        cardRefreshes == 1, tostring(cardRefreshes))
    check("smooth scroll driver hides and clears OnUpdate once landed",
        not ctl1.driver:IsShown() and ctl1.driver:GetScript("OnUpdate") == nil)

    -- Scrollbar drag: zero refreshes during drag, exactly one on StopDrag
    local cursorY = 185
    local mouseDown = true
    _G.GetCursorPosition = function() return 0, cursorY end
    _G.IsMouseButtonDown = function() return mouseDown end

    local bar = UIKit.CreateScrollBar(sf1, { minThumb = 30 })
    bar.track:SetHeight(100)
    bar.track.GetTop = function() return 200 end
    bar.track.GetBottom = function() return 100 end
    bar:Update()
    bar.thumb.GetTop = function() return 200 end
    bar.thumb.GetBottom = function() return 170 end

    cardRefreshes = 0
    bar.hit:Fire("OnMouseDown", "LeftButton")
    for step = 1, 5 do
        cursorY = 185 - step * 5
        bar.hit:GetScript("OnUpdate")(bar.hit)
    end
    check("scrollbar drag ticks perform ZERO rounded-surface refreshes", cardRefreshes == 0, tostring(cardRefreshes))
    mouseDown = false
    bar.hit:Fire("OnMouseUp", "LeftButton")
    check("scrollbar drag stop triggers exactly ONE rounded-surface refresh", cardRefreshes == 1, tostring(cardRefreshes))
end

---------------------------------------------------------------------------
-- 6. Opt-in trackPosition = true preserves all movement/snap/secret/restricted invariants
---------------------------------------------------------------------------
do
    px = 1
    local frame = env.NewFrame("Frame")
    local left, bottom, width, height = 100.2, 200.7, 37.4, 39.3
    frame.GetLeft = function() return left end
    frame.GetBottom = function() return bottom end
    frame.GetWidth = function() return width end
    frame.GetHeight = function() return height end

    SkinBase.ApplyChromeBackdrop(frame, { radius = 3, withBackground = false, trackPosition = true })
    local surface = frame._quiRoundedSurface
    InstrumentTexturePoints(surface)

    check("opt-in trackPosition=true attaches exactly one OnUpdate hook",
        frame.hooks.OnUpdate ~= nil and #frame.hooks.OnUpdate == 1)

    -- Re-applying trackPosition=true must stay idempotent
    UIKit.CreateRoundedSurface(frame, { radius = 3, trackPosition = true })
    check("re-applying trackPosition=true does not duplicate OnUpdate hooks", #frame.hooks.OnUpdate == 1)

    -- Re-applying with trackPosition=false disables the installed tracking hook
    UIKit.CreateRoundedSurface(frame, { radius = 3, trackPosition = false })
    local disabledTrackCalls = 0
    local origTrackRefresh = surface.Refresh
    surface.Refresh = function(self) disabledTrackCalls = disabledTrackCalls + 1; return origTrackRefresh(self) end
    left, bottom = left + 0.33, bottom + 0.44
    frame:Fire("OnUpdate", 0.016)
    surface.Refresh = origTrackRefresh
    check("trackPosition=false disables position-tracking OnUpdate hook", disabledTrackCalls == 0)
    UIKit.CreateRoundedSurface(frame, { radius = 3, trackPosition = true })

    -- Multi-scale fractional snapping
    local snapOk = true
    for _, scalePx in ipairs({ 0.741659224, 1.25, 2 }) do
        px = scalePx
        SkinBase.ApplyChromeBackdrop(frame, { radius = 3, withBackground = false, trackPosition = true })
        for i = 1, 10 do
            left, bottom = 100 + i * 0.13, 200 + i * 0.17
            frame:Fire("OnUpdate", 0.016)
            for _, regions in ipairs({ surface.fill, surface.border }) do
                for _, texture in pairs(regions) do
                    for _, point in ipairs(texture.points) do
                        local anchor, x, y = point[1], point[4], point[5]
                        local absX = (left + (anchor:find("RIGHT") and frame:GetWidth() or 0) + x) / scalePx
                        local absY = (bottom + (anchor:find("TOP") and frame:GetHeight() or 0) + y) / scalePx
                        if math.abs(absX - math.floor(absX + 0.5)) >= 1e-5 or math.abs(absY - math.floor(absY + 0.5)) >= 1e-5 then
                            snapOk = false
                        end
                    end
                end
            end
        end
    end
    check("opt-in trackPosition maintains physical pixel alignment across scales", snapOk)

    -- Secret & restricted measurement safety under opt-in tracking
    px = 1
    local restricted = true
    local measurements = 0
    local rFrame = env.NewFrame("Frame")
    rFrame:SetSize(37.4, 39)
    rFrame.IsAnchoringRestricted = function() return restricted end
    rFrame.GetLeft = function() measurements = measurements + 1; assert(not restricted); return 100.2 end
    rFrame.GetBottom = function() measurements = measurements + 1; assert(not restricted); return 200.7 end
    local rSurface = UIKit.CreateRoundedSurface(rFrame, { radius = 6, trackPosition = true })
    local function CheckTL(x, y)
        local p = rSurface.fill.tl.points[#rSurface.fill.tl.points]
        return near(p[4], x) and near(p[5], y)
    end
    check("opt-in tracking avoids restricted measurements at creation", measurements == 0 and CheckTL(0, 0))
    restricted = false
    rFrame:Fire("OnUpdate", 0.016)
    check("opt-in tracking recovers snapping when unrestricted", measurements > 0 and CheckTL(-0.2, 0.3))
    restricted = Secrets.MakeSecretSentinel()
    measurements = 0
    rFrame:Fire("OnUpdate", 0.016)
    check("opt-in tracking clears stale snapping on secret restriction without measuring",
        measurements == 0 and CheckTL(0, 0) and rSurface.left == nil and rSurface.bottom == nil)

    -- Secret coordinates
    local sFrame = env.NewFrame("Frame")
    local sLeft, sBottom = 100.2, 200.7
    sFrame:SetSize(37.4, 39)
    sFrame.GetLeft = function() return sLeft end
    sFrame.GetBottom = function() return sBottom end
    local sSurface = UIKit.CreateRoundedSurface(sFrame, { radius = 6, trackPosition = true })
    sLeft = Secrets.MakeSecretSentinel()
    sFrame:Fire("OnUpdate", 0.016)
    local sp = sSurface.fill.tl.points[#sSurface.fill.tl.points]
    check("opt-in tracking drops stale snapping on secret coords",
        near(sp[4], 0) and near(sp[5], 0) and not issecretvalue(sSurface.left))

    -- Hidden surface does not refresh on OnUpdate
    sSurface:Hide()
    local hiddenCalls = 0
    local origSRefresh = sSurface.Refresh
    sSurface.Refresh = function(self) hiddenCalls = hiddenCalls + 1; return origSRefresh(self) end
    sLeft, sBottom = 100.4, 200.6
    sFrame:Fire("OnUpdate", 0.016)
    check("hidden tracked surface does not refresh on OnUpdate", hiddenCalls == 0)

    -- Zero-allocation moving updates under opt-in tracking (mirrors rounded_surface_movement_test)
    local mFrame = env.NewFrame("Frame")
    local mLeft, mBottom = 100.2, 200.7
    mFrame.GetLeft = function() return mLeft end
    mFrame.GetBottom = function() return mBottom end
    UIKit.CreateRoundedSurface(mFrame, { radius = 6, trackPosition = true })
    local mGeomCalls = 0
    local function CountGeom() mGeomCalls = mGeomCalls + 1 end
    local function NoopPoint() end
    for _, regions in ipairs({ mFrame._quiRoundedSurface.fill, mFrame._quiRoundedSurface.border }) do
        for _, texture in pairs(regions) do
            texture.SetPoint = NoopPoint
            texture.ClearAllPoints = CountGeom
            texture.SetSize = CountGeom
            texture.SetWidth = CountGeom
            texture.SetHeight = CountGeom
            texture.SetTexCoord = CountGeom
        end
    end
    local mUpdate = mFrame.hooks.OnUpdate[1]
    for _ = 1, 10 do mLeft, mBottom = mLeft + 0.13, mBottom + 0.17; mUpdate() end
    mGeomCalls = 0
    local jitMod = rawget(_G, "jit")
    if jitMod and jitMod.off then jitMod.off() end
    collectgarbage("collect")
    collectgarbage("stop")
    local beforeMove = collectgarbage("count")
    for _ = 1, 1000 do
        mLeft, mBottom = mLeft + 0.13, mBottom + 0.17
        mUpdate()
    end
    local moveAllocKB = collectgarbage("count") - beforeMove
    collectgarbage("restart")
    if jitMod and jitMod.on then jitMod.on() end
    check("opt-in moving updates do not allocate tables or closures",
        moveAllocKB < 16 and mGeomCalls == 0,
        ("alloc=%.2fKB geom=%d"):format(moveAllocKB, mGeomCalls))
end

---------------------------------------------------------------------------
-- 7. AnimateValue / CancelValueAnimation: idle hiding, cancel parking, re-entrancy
---------------------------------------------------------------------------
do
    local function FindAnimDriver()
        for _, f in ipairs(env.frames) do
            if f.kind == "Frame" and f.parent == nil and f.name == nil and f:GetScript("OnUpdate") ~= nil then
                return f
            end
        end
    end

    local owner = env.NewFrame("Frame")
    local lastVal, finishedVal = nil, nil
    UIKit.AnimateValue(owner, "test", {
        fromValue = 0,
        toValue = 10,
        duration = 0.1,
        onUpdate = function(_, v) lastVal = v end,
        onFinish = function(_, v) finishedVal = v end,
    })

    local driver = FindAnimDriver()
    check("AnimateValue activates and shows animationDriver", driver ~= nil and driver:IsShown())
    check("AnimateValue fires initial onUpdate at fromValue", lastVal == 0)

    driver:GetScript("OnUpdate")(driver, 0.05)
    check("AnimateValue interpolates midpoint", near(lastVal, 5) and finishedVal == nil and driver:IsShown())

    driver:GetScript("OnUpdate")(driver, 0.05)
    check("AnimateValue completes and fires onFinish", near(lastVal, 10) and finishedVal == 10)
    check("animationDriver clears OnUpdate and hides when idle",
        driver:GetScript("OnUpdate") == nil and not driver:IsShown())

    -- CancelValueAnimation parks animationDriver immediately
    UIKit.AnimateValue(owner, "cancelMe", {
        fromValue = 0,
        toValue = 1,
        duration = 0.2,
        onUpdate = function() end,
    })
    check("animationDriver wakes up on new animation",
        driver:GetScript("OnUpdate") ~= nil and driver:IsShown())
    UIKit.CancelValueAnimation(owner, "cancelMe")
    check("CancelValueAnimation immediately clears OnUpdate and hides driver when last animation cancelled",
        driver:GetScript("OnUpdate") == nil and not driver:IsShown())

    -- Re-entrant chaining inside onFinish keeps driver active and shown
    local chainedFinished = false
    UIKit.AnimateValue(owner, "chain", {
        fromValue = 0,
        toValue = 1,
        duration = 0.05,
        onUpdate = function() end,
        onFinish = function()
            UIKit.AnimateValue(owner, "chain", {
                fromValue = 1,
                toValue = 2,
                duration = 0.05,
                onUpdate = function(_, v) lastVal = v end,
                onFinish = function() chainedFinished = true end,
            })
        end,
    })
    driver:GetScript("OnUpdate")(driver, 0.05)
    check("re-entrant AnimateValue inside onFinish keeps driver active and shown",
        driver:GetScript("OnUpdate") ~= nil and driver:IsShown() and not chainedFinished)
    driver:GetScript("OnUpdate")(driver, 0.05)
    check("chained animation completes and parks driver",
        chainedFinished and near(lastVal, 2) and driver:GetScript("OnUpdate") == nil and not driver:IsShown())

    -- Re-entrant retarget inside onUpdate at progress == 1 does not kill the replacement animation
    local retargeted = false
    local replacementFinished = false
    UIKit.AnimateValue(owner, "retarget", {
        fromValue = 0,
        toValue = 1,
        duration = 0.05,
        onUpdate = function(_, _, progress)
            if progress >= 1 and not retargeted then
                retargeted = true
                UIKit.AnimateValue(owner, "retarget", {
                    fromValue = 1,
                    toValue = 3,
                    duration = 0.1,
                    onUpdate = function(_, v) lastVal = v end,
                    onFinish = function() replacementFinished = true end,
                })
            end
        end,
        onFinish = function()
            check("superseded onFinish must not fire after in-tick retarget", false)
        end,
    })
    driver:GetScript("OnUpdate")(driver, 0.05)
    check("re-entrant retarget inside onUpdate keeps replacement alive",
        retargeted and not replacementFinished and driver:GetScript("OnUpdate") ~= nil and driver:IsShown())
    driver:GetScript("OnUpdate")(driver, 0.1)
    check("replacement animation finishes cleanly and parks driver",
        replacementFinished and near(lastVal, 3) and driver:GetScript("OnUpdate") == nil and not driver:IsShown())

    -- Re-entrant cross-key replacement inside onUpdate (cancel 'start' + start 'next' on same owner)
    -- and cross-owner chaining inside onFinish must NEVER crash Lua 5.1 next()!
    local nextFinished = false
    local owner2 = env.NewFrame("Frame")
    local owner2Finished = false
    UIKit.AnimateValue(owner, "start", {
        fromValue = 0,
        toValue = 1,
        duration = 0.05,
        onUpdate = function(_, _, progress)
            if progress > 0 then
                UIKit.CancelValueAnimation(owner, "start")
                UIKit.AnimateValue(owner, "next", {
                    fromValue = 10,
                    toValue = 20,
                    duration = 0.05,
                    onUpdate = function() end,
                    onFinish = function()
                        nextFinished = true
                        UIKit.AnimateValue(owner2, "other", {
                            fromValue = 0,
                            toValue = 5,
                            duration = 0.05,
                            onUpdate = function() end,
                            onFinish = function() owner2Finished = true end,
                        })
                    end,
                })
            end
        end,
    })
    local okCross1, errCross1 = pcall(driver:GetScript("OnUpdate"), driver, 0.025)
    check("re-entrant cancel('start') + start('next') inside onUpdate does not crash next()",
        okCross1 and driver:GetScript("OnUpdate") ~= nil, errCross1)
    local okCross2, errCross2 = pcall(driver:GetScript("OnUpdate"), driver, 0.05)
    check("cross-key & cross-owner chaining inside onFinish does not crash next() and keeps driver active",
        okCross2 and nextFinished and not owner2Finished and driver:GetScript("OnUpdate") ~= nil, errCross2)
    local okCross3, errCross3 = pcall(driver:GetScript("OnUpdate"), driver, 0.05)
    check("cross-owner chained animation completes and parks driver cleanly",
        okCross3 and owner2Finished and driver:GetScript("OnUpdate") == nil and not driver:IsShown(), errCross3)

    -- Repeated start -> finish cycles reuse states and entry pool without per-cycle allocations
    -- Pre-seed stub hook tables so harness Fire() doesn't allocate fallback {} on Show/Hide
    driver.hooks.OnShow = driver.hooks.OnShow or {}
    driver.hooks.OnHide = driver.hooks.OnHide or {}
    local noopUpdate = function() end
    local reusedOpts = { fromValue = 0, toValue = 1, duration = 0.05, onUpdate = noopUpdate }
    for _ = 1, 5 do
        UIKit.AnimateValue(owner, "reuse", reusedOpts)
        driver:GetScript("OnUpdate")(driver, 0.05)
    end
    local jitMod = rawget(_G, "jit")
    if jitMod and jitMod.off then jitMod.off() end
    collectgarbage("collect")
    collectgarbage("stop")
    local beforeAnim = collectgarbage("count")
    for _ = 1, 200 do
        UIKit.AnimateValue(owner, "reuse", reusedOpts)
        driver:GetScript("OnUpdate")(driver, 0.05)
    end
    local animAllocKB = collectgarbage("count") - beforeAnim
    collectgarbage("restart")
    if jitMod and jitMod.on then jitMod.on() end
    check("repeated AnimateValue cycles reuse state tables without per-cycle allocations",
        animAllocKB < 1, ("alloc=%.2fKB"):format(animAllocKB))

    -- Replacing another pending key from onFinish must NOT advance the replacement in the same tick
    -- AND cancelling all remaining keys from a callback must park the driver immediately (0 extra idle frame).
    local replOwner = {}
    local replProg = -1
    UIKit.AnimateValue(replOwner, "first", {
        fromValue = 0, toValue = 1, duration = 0.05,
        onUpdate = function() end,
        onFinish = function()
            UIKit.CancelValueAnimation(replOwner, "second")
            UIKit.AnimateValue(replOwner, "second", {
                fromValue = 0, toValue = 10, duration = 0.05,
                onUpdate = function(_, _, p) replProg = p end,
            })
        end,
    })
    UIKit.AnimateValue(replOwner, "second", {
        fromValue = 0, toValue = 1, duration = 0.05,
        onUpdate = function() end,
    })
    driver:GetScript("OnUpdate")(driver, 0.05)
    check("replacing another pending key inside onFinish keeps replacement at progress 0 during same tick",
        replProg == 0 and driver:GetScript("OnUpdate") ~= nil, ("replProg=%s"):format(tostring(replProg)))
    driver:GetScript("OnUpdate")(driver, 0.05)
    check("replacement key advances cleanly to 1 on subsequent tick and parks driver",
        replProg == 1 and driver:GetScript("OnUpdate") == nil and not driver:IsShown())

    local cancelOwner = {}
    UIKit.AnimateValue(cancelOwner, "k1", {
        fromValue = 0, toValue = 1, duration = 0.1,
        onUpdate = function() end,
    })
    UIKit.AnimateValue(cancelOwner, "k2", {
        fromValue = 0, toValue = 1, duration = 0.1,
        onUpdate = function(_, _, p)
            if p > 0 then
                UIKit.CancelValueAnimation(cancelOwner, "k1")
                UIKit.CancelValueAnimation(cancelOwner, "k2")
            end
        end,
    })
    driver:GetScript("OnUpdate")(driver, 0.02)
    check("cancelling all keys inside a callback parks driver immediately without an extra idle tick",
        driver:GetScript("OnUpdate") == nil and not driver:IsShown())

    -- Cross-owner replacement from onFinish must stay at progress 0 during the same tick
    -- regardless of pairs() iteration order: both crossA and crossB replace the other!
    local crossA, crossB = {}, {}
    local crossReplProgA, crossReplProgB = -1, -1
    UIKit.AnimateValue(crossA, "a", {
        fromValue = 0, toValue = 1, duration = 0.05,
        onUpdate = function() end,
        onFinish = function()
            UIKit.AnimateValue(crossB, "b", {
                fromValue = 0, toValue = 10, duration = 0.05,
                onUpdate = function(_, _, p) crossReplProgB = p end,
            })
        end,
    })
    UIKit.AnimateValue(crossB, "b", {
        fromValue = 0, toValue = 1, duration = 0.05,
        onUpdate = function() end,
        onFinish = function()
            UIKit.AnimateValue(crossA, "a", {
                fromValue = 0, toValue = 10, duration = 0.05,
                onUpdate = function(_, _, p) crossReplProgA = p end,
            })
        end,
    })
    driver:GetScript("OnUpdate")(driver, 0.05)
    local aReplacedB = (crossReplProgB == 0 and crossReplProgA == -1)
    local bReplacedA = (crossReplProgA == 0 and crossReplProgB == -1)
    check("cross-owner replacement from onFinish keeps replacement at progress 0 regardless of pairs() order",
        (aReplacedB or bReplacedA) and driver:GetScript("OnUpdate") ~= nil,
        ("progA=%s progB=%s"):format(tostring(crossReplProgA), tostring(crossReplProgB)))
    driver:GetScript("OnUpdate")(driver, 0.05)
    check("symmetric cross-owner replacements complete cleanly on next tick and park driver",
        ((aReplacedB and crossReplProgB == 1) or (bReplacedA and crossReplProgA == 1))
            and driver:GetScript("OnUpdate") == nil and not driver:IsShown(),
        ("progA=%s progB=%s"):format(tostring(crossReplProgA), tostring(crossReplProgB)))
end

---------------------------------------------------------------------------
-- 8. R2 Edge Cases: secret color wrappers, throwing __index child isolation,
--    UIKit.GetPixelSize, flyout animation finish/cancel, & additional hooks
---------------------------------------------------------------------------
do
    -- 8a. Secret color wrappers (UpdateBorderLines, CreateRoundedSurface, ManualSetBackdropBorderColor)
    local sVal = Secrets.MakeSecretSentinel()
    local sTbl = Secrets.MakeSecretSentinel()
    local sf = env.NewFrame("Frame")
    sf:SetSize(120, 40)
    local okCreate, surfOrErr = pcall(UIKit.CreateRoundedSurface, sf, {
        radius = 8, borderColor = sTbl, bgColor = sTbl,
    })
    check("CreateRoundedSurface handles secret borderColor/bgColor without throwing", okCreate, surfOrErr)
    local okUpd, errUpd = pcall(UIKit.UpdateBorderLines, sf, 1, sVal, sVal, sVal, sVal)
    check("UpdateBorderLines handles secret channels on rounded frame without throwing", okUpd, errUpd)
    local plainF = env.NewFrame("Frame")
    plainF:SetSize(120, 40)
    local plainEdges = UIKit.CreateBorderLines(plainF)
    local capturedTopColor = nil
    local origTopSetColor = plainEdges.top.SetColorTexture
    plainEdges.top.SetColorTexture = function(self, cr, cg, cb, ca)
        capturedTopColor = { cr, cg, cb, ca }
        if origTopSetColor then return origTopSetColor(self, cr, cg, cb, ca) end
    end
    local okPlain, errPlain = pcall(UIKit.UpdateBorderLines, plainF, 1, sVal, sVal, sVal, sVal)
    check("UpdateBorderLines forwards secret channels to plain edges at unchanged width",
        okPlain and capturedTopColor ~= nil and capturedTopColor[1] == sVal and capturedTopColor[4] == sVal, errPlain)
    capturedTopColor = nil
    local okPlainResize, errPlainResize = pcall(UIKit.UpdateBorderLines, plainF, 2, sVal, sVal, sVal, sVal)
    check("UpdateBorderLines retains secret channels on plain edges after resize",
        okPlainResize and capturedTopColor ~= nil and capturedTopColor[1] == sVal and capturedTopColor[4] == sVal, errPlainResize)

    -- CreateTabButton border setter must NOT corrupt secret-tinted background fill
    local tabBtn = UIKit.CreateTabButton(env.NewFrame("Frame"), { label = "Tab" })
    local fillWritesAfterSecret = 0
    local origFillSet = tabBtn._quiRoundedSurface.fill.center.SetVertexColor
    tabBtn._quiRoundedSurface.fill.center.SetVertexColor = function(self, ...)
        fillWritesAfterSecret = fillWritesAfterSecret + 1
        if origFillSet then return origFillSet(self, ...) end
    end
    tabBtn:SetBackdropColor(sVal, sVal, sVal, sVal)
    fillWritesAfterSecret = 0
    tabBtn:SetBackdropBorderColor(0.2, 0.4, 0.6, 1)
    check("CreateTabButton SetBackdropBorderColor preserves secret-tinted fill without writing nil",
        fillWritesAfterSecret == 0)
    local manualF = env.NewFrame("Frame")
    manualF:SetSize(120, 40)
    SkinBase.ApplyChromeBackdrop(manualF, { radius = 8, background = true })
    local okMB, errMB = pcall(function()
        manualF:SetBackdropColor(1, 0, 0, sVal)
        manualF:SetBackdropBorderColor(1, 0, 0, sVal)
    end)
    check("ManualSetBackdropColor/BorderColor handle secret alpha without throwing", okMB, errMB)

    -- 8b. Throwing __index child does NOT abort RefreshRoundedSurfaces sibling traversal
    local container = env.NewFrame("Frame")
    container:SetSize(300, 200)
    local badChild = setmetatable({}, {
        __index = function() error("restricted child __index") end,
    })
    local goodLeft, goodBottom = 20.1, 20.1
    local goodChild = env.NewFrame("Frame", nil, container)
    goodChild:SetSize(80, 30)
    goodChild.GetLeft = function() return goodLeft end
    goodChild.GetBottom = function() return goodBottom end
    local goodSurf = UIKit.CreateRoundedSurface(goodChild, { radius = 6 })
    container.GetChildren = function() return badChild, goodChild end
    goodLeft, goodBottom = 45.3, 33.7
    local okTrav, errTrav = pcall(UIKit.RefreshRoundedSurfaces, container)
    check("throwing __index on one child does not abort sibling RefreshRoundedSurfaces",
        okTrav and math.abs(goodSurf.left - 45.3) < 1e-6 and math.abs(goodSurf.bottom - 33.7) < 1e-6,
        errTrav)

    -- 8c. UIKit.GetPixelSize delegates to core pixel size (not hardcoded 1)
    px = 0.741659224
    local pxOut = UIKit.GetPixelSize(sf)
    check("UIKit.GetPixelSize returns live pixel size instead of hardcoded 1",
        type(pxOut) == "number" and math.abs(pxOut - px) < 1e-6,
        ("got=%s expected=%s"):format(tostring(pxOut), tostring(px)))

    -- 8d. Source-level checks for drag-stop / resize-end / relayout / flyout refresh hooks
    local function ReadAll(path)
        local f = assert(io.open(path, "rb"))
        local s = f:read("*a")
        f:close()
        return s
    end
    local fw = ReadAll("QUI_Options/framework.lua")
    local lms = ReadAll("modules/layout/layoutmode_settings.lua")
    local tips = ReadAll("modules/skinning/system/tooltips.lua")
    local rc = ReadAll("modules/skinning/notifications/readycheck.lua")
    local comp = ReadAll("QUI_CDM/cdm/settings/composer.lua")
    local wiz = ReadAll("QUI_Options/wizard.lua")
    local ib = ReadAll("modules/infobar/settings/infobar_content.lua")
    local sh = ReadAll("QUI_Options/shared.lua")
    local sls = ReadAll("core/settings_layout_shared.lua")
    local nav = ReadAll("QUI_Options/navigation.lua")
    local loot = ReadAll("modules/skinning/notifications/loot.lua")
    local angler = ReadAll("QUI_UnderlightAnglerHelper/angler/window.lua")
    -- Vertical-only move (topChanged without leftChanged/resize) must update tl/tr corners
    local vFrame = env.NewFrame("Frame")
    vFrame:SetSize(120, 40)
    local vLeft, vBottom = 10.2, 20.4
    vFrame.GetLeft = function() return vLeft end
    vFrame.GetBottom = function() return vBottom end
    local vSurf = UIKit.CreateRoundedSurface(vFrame, { radius = 6 })
    local tlAnchorCalls = 0
    local origTLSetPoint = vSurf.fill.tl.SetPoint
    vSurf.fill.tl.SetPoint = function(self, ...)
        tlAnchorCalls = tlAnchorCalls + 1
        return origTLSetPoint(self, ...)
    end
    vBottom = 35.8
    vSurf:Refresh()
    check("vertical-only move updates tl/tr corner anchors via topChanged",
        tlAnchorCalls > 0 and math.abs(vSurf.bottom - 35.8) < 1e-6,
        ("tlAnchorCalls=%d"):format(tlAnchorCalls))

    -- Rounded UpdateBorderLines borderShown cache skips redundant SetShown calls
    local rbFrame = env.NewFrame("Frame")
    rbFrame:SetSize(100, 30)
    local rbSurf = UIKit.CreateRoundedSurface(rbFrame, { radius = 6 })
    local borderShowCalls = 0
    local origBorderSetShown = rbSurf.border.top.SetShown
    rbSurf.border.top.SetShown = function(self, shown)
        borderShowCalls = borderShowCalls + 1
        if origBorderSetShown then return origBorderSetShown(self, shown) end
    end
    UIKit.UpdateBorderLines(rbFrame, 1, 1, 1, 1, 1, false)
    borderShowCalls = 0
    UIKit.UpdateBorderLines(rbFrame, 1, 0.5, 0.5, 0.5, 1, false)
    check("rounded UpdateBorderLines borderShown cache skips redundant SetShown calls",
        borderShowCalls == 0, ("borderShowCalls=%d"):format(borderShowCalls))

    check("QUI_Options/framework.lua uses SetBorderColor on rounded dropdown and refreshes on drag/resize end",
        fw:find("UIKit.RefreshRoundedSurfaces", 1, true) ~= nil
            and fw:find("rounded:SetBorderColor(", 1, true) ~= nil)
    check("modules/layout/layoutmode_settings.lua uses UIKit.GetPixelSize, debounces scrollbar refresh, and resets drag on hide",
        lms:find("UIKit.RefreshRoundedSurfaces", 1, true) ~= nil
            and lms:find("ScheduleRefreshRoundedSurfaces", 1, true) ~= nil
            and lms:find("ScheduleScrollSettleRefresh", 1, true) ~= nil
            and lms:find("OnMouseUp", 1, true) ~= nil
            and lms:find('scrollBar:HookScript("OnHide"', 1, true) ~= nil
            and lms:find('panel:HookScript("OnHide"', 1, true) ~= nil
            and lms:find("ns.UIKit.GetPixelSize", 1, true) ~= nil
            and lms:find("ns.Scaling", 1, true) == nil)
    local adc = ReadAll("modules/trackers/settings/aura_displays_create.lua")
    local adct = ReadAll("modules/trackers/settings/aura_displays_content.lua")
    local gfs = ReadAll("QUI_GroupFrames/groupframes/settings/group_frames_surface.lua")
    check("modules/trackers/settings/aura_displays_create.lua refreshes rounded surfaces on dialog drag stop",
        adc:find("RefreshRoundedSurfaces(self)", 1, true) ~= nil)
    check("modules/trackers/settings/aura_displays_content.lua refreshes rounded surfaces on export and quick-create drag stop",
        select(2, adct:gsub("RefreshRoundedSurfaces%(self%)", "")) >= 2)
    check("QUI_GroupFrames/groupframes/settings/group_frames_surface.lua schedules header refresh on Party/Raid reanchor",
        gfs:find("ScheduleRefreshRoundedSurfaces(header)", 1, true) ~= nil)
    check("modules/skinning/system/tooltips.lua opts into trackPosition = true",
        tips:find("trackPosition = true", 1, true) ~= nil)
    check("modules/skinning/notifications/readycheck.lua refreshes rounded surfaces after deferred anchor",
        rc:find("RefreshRoundedSurfaces", 1, true) ~= nil)
    check("QUI_CDM/cdm/settings/composer.lua uses SetBorderColor and refreshes popup buttons and drags",
        comp:find("RefreshRoundedSurfaces", 1, true) ~= nil
            and comp:find("surface:SetBorderColor(", 1, true) ~= nil
            and comp:find("ScheduleRefreshRoundedSurfaces(popup)", 1, true) ~= nil)
    check("QUI_Options/wizard.lua refreshes rounded surfaces on drag end",
        wiz:find("RefreshRoundedSurfaces", 1, true) ~= nil)
    check("modules/infobar/settings/infobar_content.lua uses UIKit.GetPixelSize and refreshes direct scroll",
        ib:find("ScheduleRefreshRoundedSurfaces", 1, true) ~= nil
            and ib:find("ns.UIKit.GetPixelSize", 1, true) ~= nil
            and ib:find("ns.Scaling", 1, true) == nil)
    check("QUI_Options/shared.lua guards OnVerticalScroll during controller writes & native thumb drag and cancels easing on MouseDown",
        sh:find("if ctl and ctl.writing then return end", 1, true) ~= nil
            and sh:find("if ctl and ctl.Cancel then ctl:Cancel() end", 1, true) ~= nil
            and sh:find('scrollBar:HookScript("OnMouseUp"', 1, true) ~= nil)
    check("core/settings_layout_shared.lua refreshes rounded surfaces on sibling reflow & relayoutSections",
        sls:find("ScheduleRefreshRoundedSurfaces", 1, true) ~= nil
            and select(2, sls:gsub("ScheduleRefreshRoundedSurfaces", "")) >= 3)
    check("QUI_Options/navigation.lua refreshes rounded surfaces on flyout animation finish & cancel",
        nav:find("ScheduleRefreshRoundedSurfaces", 1, true) ~= nil
            and nav:find("onFinish", 1, true) ~= nil
            and select(2, nav:gsub("RefreshRoundedSurfaces%(", "")) >= 2)
    -- Verify each loot.lua refresh site individually (drag stop, RepositionAllRolls reflow, preview drag)
    local lootRepositionBlock = loot:match("local function RepositionAllRolls%(%)(.-)\nend") or ""
    local lootPreviewBlock = loot:match("if rollAnchor then.-for j = 2, previewCount do(.-)\n%s*end\n%s*end%)") or ""
    check("modules/skinning/notifications/loot.lua refreshes rounded surfaces on main drag stop",
        loot:find("self:StopMovingOrSizing()\n        if ns.UIKit and ns.UIKit.RefreshRoundedSurfaces then\n            ns.UIKit.RefreshRoundedSurfaces(self)", 1, true) ~= nil)
    check("modules/skinning/notifications/loot.lua refreshes rounded surfaces on live roll reflow (RepositionAllRolls)",
        lootRepositionBlock:find("RefreshRoundedSurfaces(frame)", 1, true) ~= nil)
    check("modules/skinning/notifications/loot.lua refreshes rounded surfaces on preview drag (anchor + pooled rows)",
        loot:find("rollAnchor:SetPoint(point, UIParent, relPoint, x, y + ROLL_FRAME_HEIGHT)\n                end\n                if ns.UIKit and ns.UIKit.RefreshRoundedSurfaces then\n                    ns.UIKit.RefreshRoundedSurfaces(self)", 1, true) ~= nil
            and lootPreviewBlock:find("RefreshRoundedSurfaces(rollPreviewFramePool[j])", 1, true) ~= nil)
    check("QUI_UnderlightAnglerHelper/angler/window.lua refreshes rounded surfaces on drag stop",
        angler:find("RefreshRoundedSurfaces", 1, true) ~= nil)
    local bmSrc = ReadAll("modules/qol/blizzard_mover.lua")
    local anchSrc = ReadAll("modules/layout/anchoring.lua")
    local fsSrc = ReadAll("core/settings/full_surface.lua")
    check("blizzard_mover schedules rounded refresh on endDrag, pushScale, applyFrameSettings, and reassertLayout",
        select(2, bmSrc:gsub("ScheduleRefreshRoundedSurfaces%(", "")) >= 4)
    check("anchoring.lua schedules rounded refresh in AnchorOrPin and propagates to anchored descendants",
        anchSrc:find("ScheduleAnchorRoundedRefresh(", 1, true) ~= nil
            and anchSrc:find("ScheduleAnchoredDescendantsRoundedRefresh(", 1, true) ~= nil)
    local alertsSrc = ReadAll("modules/skinning/notifications/alerts.lua")
    check("alerts.lua schedules rounded refresh on stack reflow and holder moves",
        alertsSrc:find("ScheduleAlertRoundedRefresh(", 1, true) ~= nil
            and alertsSrc:find("RegisterRoundedRefreshListener(", 1, true) ~= nil)
    check("full_surface.lua schedules rounded refresh on Reflow, detached preview drag stop, Redock, and inline collapse via ns.UIKit",
        fsSrc:find("ScheduleRefreshRoundedSurfaces(window)", 1, true) ~= nil
            and fsSrc:find("ScheduleRefreshRoundedSurfaces(panel)", 1, true) ~= nil
            and fsSrc:find("ns.UIKit.ScheduleRefreshRoundedSurfaces(container)", 1, true) ~= nil
            and fsSrc:find("function P.Redock()", 1, true) ~= nil)
end

---------------------------------------------------------------------------
-- 11. Behavioral tests for R7 choke points:
--     - Initially unanchored CreateRoundedSurface (e.g. Guided Aura dropdown)
--     - UpdateUIPanelPositions post-hook on skinned Blizzard panels
--     - Real QUI_LayoutMode proxy + child-overlay OnDragStop, NudgeMover, ResetToCenter
--     - Real QUI_LootRollAnchor SetPoint/StopMovingOrSizing refreshing live & preview rows
---------------------------------------------------------------------------
do
    -- 11a. Initially unanchored CreateRoundedSurface schedules a deferred snap once anchored
    local savedPx = px
    px = 0.64
    FlushTimers()
    local anchored = false
    local ddFrame = env.NewFrame("Button")
    ddFrame:SetSize(180, 22)
    ddFrame.GetLeft = function() return anchored and 100.3 or nil end
    ddFrame.GetBottom = function() return anchored and 200.3 or nil end
    local ddSurf = UIKit.CreateRoundedSurface(ddFrame, { radius = 5 })
    InstrumentTexturePoints(ddSurf)
    check("unanchored CreateRoundedSurface starts with nil left and queues deferred refresh",
        ddSurf.left == nil and #queuedTimers == 1,
        ("left=%s timers=%d"):format(tostring(ddSurf.left), #queuedTimers))
    anchored = true
    FlushTimers()
    AssertPixelSnapped(ddFrame, ddSurf, 100.3, 200.3, px,
        "unanchored CreateRoundedSurface snaps to 0.64px grid after deferred flush")

    -- Re-skinning an existing unanchored/restricted surface must NOT queue duplicate timers
    -- (regression guard for communities_inner_controls_test)
    local reskinFrame = env.NewFrame("Button")
    reskinFrame:SetSize(120, 22)
    reskinFrame.GetLeft = function() return nil end
    reskinFrame.GetBottom = function() return nil end
    UIKit.CreateRoundedSurface(reskinFrame, { radius = 5 })
    FlushTimers()
    UIKit.CreateRoundedSurface(reskinFrame, { radius = 5 })
    check("re-skinning an existing unanchored surface queues 0 timers",
        #queuedTimers == 0, ("timers=%d"):format(#queuedTimers))

    -- Partially-measurable frame (left==nil, bottom~=nil) queues 0 timers, and
    -- RefreshRoundedSurfaces uses SafeCallMethod (works even when ns.SafeCall drops extra args)
    local partialFrame = env.NewFrame("Frame")
    partialFrame:SetSize(200, 40)
    partialFrame.GetLeft = function() return nil end
    partialFrame.GetBottom = function() return 0 end
    UIKit.CreateRoundedSurface(partialFrame, { radius = 6 })
    check("partially-measurable CreateRoundedSurface (bottom=0) queues 0 timers",
        #queuedTimers == 0, ("timers=%d"):format(#queuedTimers))
    local origSafeCall = env.ns.SafeCall
    env.ns.SafeCall = function(_, fn) fn() end
    local okRefresh, errRefresh = pcall(UIKit.RefreshRoundedSurfaces, ddFrame)
    env.ns.SafeCall = origSafeCall
    check("RefreshRoundedSurfaces passes self via SafeCallMethod when SafeCall drops extra args",
        okRefresh, tostring(errRefresh))

    -- 11b. UpdateUIPanelPositions post-hook refreshes moved Blizzard UI panels
    local hookCallbacks = {}
    local origHook = _G.hooksecurefunc
    local origUpdateUI = _G.UpdateUIPanelPositions
    local origUpdateScaleFit = _G.UpdateScaleForFitForOpenPanels
    local origShowUIPanel = _G.ShowUIPanel
    local origHideUIPanel = _G.HideUIPanel
    local origGetUIPanel = _G.GetUIPanel
    local function installTimerAndHookMocks()
        _G.C_Timer = {
            After = function(delay, fn)
                queuedTimers[#queuedTimers + 1] = { delay = delay, fn = fn }
            end,
        }
        _G.hooksecurefunc = function(a, b, c)
            if type(a) == "string" and type(b) == "function" then
                hookCallbacks[a] = hookCallbacks[a] or {}
                hookCallbacks[a][#hookCallbacks[a] + 1] = b
            elseif type(a) == "table" and type(b) == "string" and type(c) == "function" then
                local orig = a[b]
                a[b] = function(...)
                    local r1, r2, r3, r4 = nil, nil, nil, nil
                    if orig then r1, r2, r3, r4 = orig(...) end
                    c(...)
                    return r1, r2, r3, r4
                end
            end
        end
    end

    local uiEnv2 = dofile("tests/helpers/character_chrome_harness.lua").Build()
    installTimerAndHookMocks()
    local leftPanel = uiEnv2.NewFrame("Frame")
    leftPanel:SetSize(338, 424)
    local panelLeft, panelBottom = 16.0, 120.0
    leftPanel.GetLeft = function() return panelLeft end
    leftPanel.GetBottom = function() return panelBottom end
    local centerPanel = uiEnv2.NewFrame("Frame")
    centerPanel:SetSize(400, 500)
    local centerLeft, centerBottom = 380.0, 120.0
    centerPanel.GetLeft = function() return centerLeft end
    centerPanel.GetBottom = function() return centerBottom end
    _G.UpdateUIPanelPositions = function(cur)
        local cbs = hookCallbacks.UpdateUIPanelPositions
        if cbs then
            for i = 1, #cbs do cbs[i](cur) end
        end
    end
    _G.UpdateScaleForFitForOpenPanels = function()
        local cbs = hookCallbacks.UpdateScaleForFitForOpenPanels
        if cbs then
            for i = 1, #cbs do cbs[i]() end
        end
    end
    _G.ShowUIPanel = function(f)
        local cbs = hookCallbacks.ShowUIPanel
        if cbs then
            for i = 1, #cbs do cbs[i](f) end
        end
    end
    _G.HideUIPanel = function(f)
        local cbs = hookCallbacks.HideUIPanel
        if cbs then
            for i = 1, #cbs do cbs[i](f) end
        end
    end
    _G.GetUIPanel = function(slot)
        if slot == "left" then return leftPanel end
        if slot == "center" then return centerPanel end
        return nil
    end
    uiEnv2.core.GetPixelSize = function() return px end
    uiEnv2.core.Pixels = function(_, v) return v * px end
    uiEnv2.ns.Helpers.IsSecretValue = issecretvalue
    assert(Secrets.LoadInstrumented("core/uikit.lua"))("QUI", uiEnv2.ns)
    local UIKit2 = uiEnv2.ns.UIKit
    local lpSurf = UIKit2.CreateRoundedSurface(leftPanel, { radius = 8 })
    InstrumentTexturePoints(lpSurf)
    local cpSurf = UIKit2.CreateRoundedSurface(centerPanel, { radius = 8 })
    InstrumentTexturePoints(cpSurf)
    FlushTimers()
    panelLeft = 40.3
    centerLeft = 412.3
    _G.UpdateUIPanelPositions(leftPanel)
    FlushTimers()
    AssertPixelSnapped(leftPanel, lpSurf, panelLeft, panelBottom, px,
        "UpdateUIPanelPositions hook snaps passed Blizzard panel to 0.64px grid")
    AssertPixelSnapped(centerPanel, cpSurf, centerLeft, centerBottom, px,
        "UpdateUIPanelPositions hook snaps active GetUIPanel slot to 0.64px grid")
    panelLeft = 58.3
    centerLeft = 430.3
    _G.UpdateScaleForFitForOpenPanels()
    FlushTimers()
    AssertPixelSnapped(leftPanel, lpSurf, panelLeft, panelBottom, px,
        "UpdateScaleForFitForOpenPanels hook snaps active left panel to 0.64px grid")
    AssertPixelSnapped(centerPanel, cpSurf, centerLeft, centerBottom, px,
        "UpdateScaleForFitForOpenPanels hook snaps active center panel to 0.64px grid")
    panelLeft = 72.3
    centerLeft = 444.3
    _G.ShowUIPanel(centerPanel)
    FlushTimers()
    AssertPixelSnapped(leftPanel, lpSurf, panelLeft, panelBottom, px,
        "ShowUIPanel hook snaps active left panel to 0.64px grid")
    centerLeft = 18.3
    _G.HideUIPanel(leftPanel)
    FlushTimers()
    AssertPixelSnapped(centerPanel, cpSurf, centerLeft, centerBottom, px,
        "HideUIPanel hook snaps slid center panel to 0.64px grid")

    -- 11c. Behavioral QUI_LayoutMode test: BOTH proxy & child-overlay handles refresh on
    --      OnDragStop, NudgeMover, AND ResetToCenter!
    local lmEnv = dofile("tests/helpers/character_chrome_harness.lua").Build()
    installTimerAndHookMocks()
    lmEnv.core.GetPixelSize = function() return px end
    lmEnv.core.Pixels = function(_, v) return v * px end
    lmEnv.ns.Helpers.IsSecretValue = issecretvalue
    lmEnv.ns.L = setmetatable({}, { __index = function(_, k) return k end })
    lmEnv.ns.Addon = lmEnv.core
    lmEnv.core.db = { profile = { frameAnchoring = {}, layoutMode = {} }, RegisterCallback = function() end }
    assert(Secrets.LoadInstrumented("core/uikit.lua"))("QUI", lmEnv.ns)
    local lmUIKit = lmEnv.ns.UIKit
    local origUIParent = _G.UIParent
    local uiP = lmEnv.NewFrame("Frame")
    uiP:SetSize(1920, 1080)
    uiP.GetCenter = function() return 960, 540 end
    _G.UIParent = uiP
    local origCreateFrameLM = _G.CreateFrame
    _G.CreateFrame = function(ft, name, parent, tmpl)
        local f = origCreateFrameLM(ft, name, parent, tmpl)
        f.IsVisible = function(self) return self:IsShown() end
        f.GetCenter = function(self)
            local l = self.GetLeft and self:GetLeft()
            local b = self.GetBottom and self:GetBottom()
            if l and b then return l + (self:GetWidth() or 0) / 2, b + (self:GetHeight() or 0) / 2 end
            return 960 + (self._ox or 0), 540 + (self._oy or 0)
        end
        local origSP = f.SetPoint
        f.SetPoint = function(self, pt, rel, relPt, x, y)
            if type(x) == "number" then self._ox = x end
            if type(y) == "number" then self._oy = y end
            if origSP then return origSP(self, pt, rel, relPt, x, y) end
        end
        return f
    end
    local origIsShift = _G.IsShiftKeyDown
    local origIsCtrl = _G.IsControlKeyDown
    local origIsAlt = _G.IsAltKeyDown
    local origInCombat = _G.InCombatLockdown
    _G.IsShiftKeyDown = function() return false end
    _G.IsControlKeyDown = function() return false end
    _G.IsAltKeyDown = function() return false end
    _G.InCombatLockdown = function() return false end
    assert(loadfile("modules/layout/layoutmode.lua"))("QUI", lmEnv.ns)
    local LM = lmEnv.ns.QUI_LayoutMode
    local proxyFrame = _G.CreateFrame("Frame", "TestProxyFrame", uiP)
    proxyFrame:SetSize(200, 60)
    proxyFrame:Show()
    proxyFrame._ox, proxyFrame._oy = 0, 0
    proxyFrame.GetLeft = function(self) return 960 + (self._ox or 0) - 100 end
    proxyFrame.GetBottom = function(self) return 540 + (self._oy or 0) - 30 end
    local proxySurf = lmUIKit.CreateRoundedSurface(proxyFrame, { radius = 6 })
    InstrumentTexturePoints(proxySurf)

    local overlayFrame = _G.CreateFrame("Frame", "TestOverlayFrame", uiP)
    overlayFrame:SetSize(280, 200)
    overlayFrame:Show()
    overlayFrame._ox, overlayFrame._oy = 0, 0
    overlayFrame.GetLeft = function(self) return 960 + (self._ox or 0) - 140 end
    overlayFrame.GetBottom = function(self) return 540 + (self._oy or 0) - 100 end
    local overlaySurf = lmUIKit.CreateRoundedSurface(overlayFrame, { radius = 8 })
    InstrumentTexturePoints(overlaySurf)

    LM:RegisterElement({
        key = "testProxy", label = "Proxy", category = "Test",
        getFrame = function() return proxyFrame end,
        getSize = function() return 200, 60 end,
        isEnabled = function() return true end,
    })
    LM:RegisterElement({
        key = "testOverlay", label = "Overlay", category = "Test",
        isOwned = true,
        getFrame = function() return overlayFrame end,
        isEnabled = function() return true end,
    })
    local scheduledFrames = {}
    local origSched = lmUIKit.ScheduleRefreshRoundedSurfaces
    lmUIKit.ScheduleRefreshRoundedSurfaces = function(root)
        scheduledFrames[root] = (scheduledFrames[root] or 0) + 1
        return origSched(root)
    end
    LM:Open()
    local proxyH = assert(LM._handles.testProxy, "proxy handle created")
    local overlayH = assert(LM._handles.testOverlay, "overlay handle created")
    check("LayoutMode creates proxy handle for getSize and child-overlay for owned frame",
        not proxyH._isChildOverlay and overlayH._isChildOverlay == true)

    -- Drag-stop on proxy AND child-overlay
    scheduledFrames = {}
    proxyH._ox, proxyH._oy = 37.3, -15.3
    proxyH._dragging = true
    proxyH.scripts.OnDragStop(proxyH)
    overlayFrame._ox, overlayFrame._oy = 53.3, 21.3
    overlayH._dragging = true
    overlayH.scripts.OnDragStop(overlayH)
    FlushTimers()
    check("LayoutMode OnDragStop schedules refresh for BOTH proxy and child-overlay frames",
        (scheduledFrames[proxyFrame] or 0) >= 1 and (scheduledFrames[overlayFrame] or 0) >= 1,
        ("proxy=%d overlay=%d"):format(scheduledFrames[proxyFrame] or 0, scheduledFrames[overlayFrame] or 0))
    AssertPixelSnapped(overlayFrame, overlaySurf, overlayFrame:GetLeft(), overlayFrame:GetBottom(), px,
        "child-overlay frame snaps cleanly after OnDragStop")

    -- NudgeMover on proxy AND child-overlay
    scheduledFrames = {}
    LM:NudgeMover("testProxy", 1.3, 0)
    LM:NudgeMover("testOverlay", 1.3, 0)
    FlushTimers()
    check("LayoutMode NudgeMover schedules refresh for BOTH proxy and child-overlay frames",
        (scheduledFrames[proxyFrame] or 0) >= 1 and (scheduledFrames[overlayFrame] or 0) >= 1,
        ("proxy=%d overlay=%d"):format(scheduledFrames[proxyFrame] or 0, scheduledFrames[overlayFrame] or 0))
    AssertPixelSnapped(overlayFrame, overlaySurf, overlayFrame:GetLeft(), overlayFrame:GetBottom(), px,
        "child-overlay frame snaps cleanly after NudgeMover")

    -- Indirect anchored-descendant propagation in LayoutMode:
    -- testOverlay anchored to testProxy -> nudging testProxy refreshes testOverlay too
    lmEnv.core.db.profile.frameAnchoring.testOverlay = { parent = "testProxy", point = "TOP", relative = "BOTTOM" }
    scheduledFrames = {}
    LM:NudgeMover("testProxy", 1.3, 0)
    FlushTimers()
    check("LayoutMode moving parent element schedules refresh for anchored descendant",
        (scheduledFrames[overlayFrame] or 0) >= 1,
        ("overlay=%d"):format(scheduledFrames[overlayFrame] or 0))
    lmEnv.core.db.profile.frameAnchoring.testOverlay = nil

    -- ResetToCenter on proxy AND child-overlay
    scheduledFrames = {}
    LM:ResetToCenter("testProxy")
    LM:ResetToCenter("testOverlay")
    FlushTimers()
    check("LayoutMode ResetToCenter schedules refresh for BOTH proxy and child-overlay frames",
        (scheduledFrames[proxyFrame] or 0) >= 1 and (scheduledFrames[overlayFrame] or 0) >= 1,
        ("proxy=%d overlay=%d"):format(scheduledFrames[proxyFrame] or 0, scheduledFrames[overlayFrame] or 0))

    -- 11d. Behavioral QUI_LootRollAnchor move test: hidden anchor refreshes UIParent-parented
    --      live AND preview roll frames on SetPoint & StopMovingOrSizing!
    local lootEnv = dofile("tests/helpers/character_chrome_harness.lua").Build()
    installTimerAndHookMocks()
    lootEnv.core.GetPixelSize = function() return px end
    lootEnv.core.Pixels = function(_, v) return v * px end
    lootEnv.ns.Helpers.IsSecretValue = issecretvalue
    lootEnv.ns.Helpers.ApplyFontWithFallback = function() end
    lootEnv.ns.Helpers.ApplyBarStyle = function() end
    lootEnv.ns.Helpers.ApplyIconStyle = function() end
    lootEnv.ns.Helpers.SetFrameBackdropColor = function() end
    lootEnv.ns.Helpers.SetFrameBackdropBorderColor = function() end
    lootEnv.ns.LSM = { Fetch = function() return "Fonts\\FRIZQT__.TTF" end }
    lootEnv.ns.Addon = lootEnv.core
    lootEnv.core.db = { profile = { general = { font = "Quazii" }, loot = { enabled = true }, lootRoll = { enabled = true, maxFrames = 2 } } }
    assert(Secrets.LoadInstrumented("core/uikit.lua"))("QUI", lootEnv.ns)
    local lootUIKit = lootEnv.ns.UIKit
    local origTinsert, origTremove = _G.tinsert, _G.tremove
    _G.tinsert, _G.tremove = table.insert, table.remove
    assert(loadfile("modules/skinning/notifications/loot.lua"))("QUI", lootEnv.ns)
    local function findUp(fn, wanted, seen)
        seen = seen or {}
        if seen[fn] then return nil end
        seen[fn] = true
        for i = 1, 200 do
            local n, v = debug.getupvalue(fn, i)
            if not n then return nil end
            if n == wanted then return v end
            if type(v) == "function" then
                local r = findUp(v, wanted, seen)
                if r then return r end
            end
        end
    end
    local CreateRollAnchorFn = assert(findUp(lootEnv.core.Loot.ShowRollPreview, "CreateRollAnchor"))
    local activeRollsTbl = assert(findUp(lootEnv.core.Loot.ShowRollPreview, "activeRolls"))
    local previewPoolTbl = assert(findUp(lootEnv.core.Loot.ShowRollPreview, "rollPreviewFramePool"))
    local rollAnchorFrame = CreateRollAnchorFn()
    check("QUI_LootRollAnchor is hidden by default", not rollAnchorFrame:IsShown())
    local liveRow = lootEnv.NewFrame("Frame")
    liveRow:SetSize(340, 50)
    local anchorX, anchorY = 100.0, 400.0
    liveRow.GetLeft = function() return anchorX end
    liveRow.GetBottom = function() return anchorY - 50 end
    local liveSurf = lootUIKit.CreateRoundedSurface(liveRow, { radius = 8 })
    InstrumentTexturePoints(liveSurf)
    activeRollsTbl[1] = liveRow

    local prevRow = lootEnv.NewFrame("Frame")
    prevRow:SetSize(340, 50)
    prevRow.GetLeft = function() return anchorX end
    prevRow.GetBottom = function() return anchorY - 104 end
    local prevSurf = lootUIKit.CreateRoundedSurface(prevRow, { radius = 8 })
    InstrumentTexturePoints(prevSurf)
    previewPoolTbl[1] = prevRow
    FlushTimers()

    -- Move the hidden roll anchor -> both UIParent-parented roll rows must re-snap!
    anchorX, anchorY = 137.3, 412.3
    rollAnchorFrame:SetPoint("CENTER", uiP, "CENTER", 37.3, 12.3)
    FlushTimers()
    AssertPixelSnapped(liveRow, liveSurf, anchorX, anchorY - 50, px,
        "moving hidden QUI_LootRollAnchor snaps visible live roll row at 0.64px")
    AssertPixelSnapped(prevRow, prevSurf, anchorX, anchorY - 104, px,
        "moving hidden QUI_LootRollAnchor snaps visible preview roll row at 0.64px")

    -- Indirect parent move (no SetPoint on QUI_LootRollAnchor itself):
    -- scheduling refresh on hidden rollAnchorFrame triggers its registered listener in 1 flush!
    anchorX, anchorY = 171.3, 429.3
    lootUIKit.ScheduleRefreshRoundedSurfaces(rollAnchorFrame)
    FlushTimers()
    AssertPixelSnapped(liveRow, liveSurf, anchorX, anchorY - 50, px,
        "indirect QUI_LootRollAnchor refresh snaps visible live roll row in single flush")
    AssertPixelSnapped(prevRow, prevSurf, anchorX, anchorY - 104, px,
        "indirect QUI_LootRollAnchor refresh snaps visible preview roll row in single flush")

    -- 11e. Behavioral alerts.lua test: stack reflow (AdjustQueuedAnchors / AdjustSimpleAnchors /
    --      AdjustAnchorFrameAnchors) + QUI_AlertFrameHolder / QUI_EventToastHolder moves
    local alertEnv = dofile("tests/helpers/character_chrome_harness.lua").Build()
    installTimerAndHookMocks()
    alertEnv.core.GetPixelSize = function() return px end
    alertEnv.core.Pixels = function(_, v) return v * px end
    alertEnv.ns.Helpers.IsSecretValue = issecretvalue
    alertEnv.ns.Helpers.SetFrameBackdropColor = function() end
    alertEnv.ns.Helpers.SetFrameBackdropBorderColor = function() end
    alertEnv.ns.Helpers.CreateStateTable = function() return setmetatable({}, { __mode = "k" }) end
    alertEnv.ns.L = setmetatable({}, { __index = function(_, k) return k end })
    alertEnv.ns.Addon = alertEnv.core
    alertEnv.core.db = { profile = { general = { skinAlerts = true }, alerts = { enabled = true } } }
    assert(Secrets.LoadInstrumented("core/uikit.lua"))("QUI", alertEnv.ns)
    local alertUIKit = alertEnv.ns.UIKit

    local origAlertFrame = _G.AlertFrame
    local origEventToast = _G.EventToastManagerFrame
    local origGroupLoot = _G.GroupLootContainer
    local origBNToast = _G.BNToastFrame
    local origTalkingHead = _G.TalkingHeadFrame
    _G.TalkingHeadFrame = {}
    local mockAlert1 = _G.CreateFrame("Frame", "MockQueuedAlert1", uiP)
    mockAlert1:SetSize(250, 56)
    mockAlert1:Show()
    local a1Left, a1Bottom = 200.0, 500.0
    mockAlert1.GetLeft = function() return a1Left end
    mockAlert1.GetBottom = function() return a1Bottom end
    local a1Surf = alertUIKit.CreateRoundedSurface(mockAlert1, { radius = 8 })
    InstrumentTexturePoints(a1Surf)
    local mockSimpleAlert = _G.CreateFrame("Frame", "MockSimpleAlert", uiP)
    mockSimpleAlert:SetSize(250, 56)
    mockSimpleAlert:Show()
    local asLeft, asBottom = 200.0, 439.0
    mockSimpleAlert.GetLeft = function() return asLeft end
    mockSimpleAlert.GetBottom = function() return asBottom end
    local asSurf = alertUIKit.CreateRoundedSurface(mockSimpleAlert, { radius = 8 })
    InstrumentTexturePoints(asSurf)
    local mockEventToast = _G.CreateFrame("Frame", "EventToastManagerFrame", uiP)
    mockEventToast:SetSize(300, 60)
    mockEventToast:Show()
    local etLeft, etBottom = 300.0, 700.0
    mockEventToast.GetLeft = function() return etLeft end
    mockEventToast.GetBottom = function() return etBottom end
    local etSurf = alertUIKit.CreateRoundedSurface(mockEventToast, { radius = 8 })
    InstrumentTexturePoints(etSurf)
    local queuedSubSys = {
        alertFramePool = {
            EnumerateActive = function()
                local done = false
                return function()
                    if done then return nil end
                    done = true
                    return mockAlert1
                end
            end,
        },
    }
    local simpleSubSys = { alertFrame = mockSimpleAlert }
    local mockAlertRoot = _G.CreateFrame("Frame", "AlertFrame", uiP)
    mockAlertRoot.alertFrameSubSystems = { queuedSubSys, simpleSubSys }
    mockAlertRoot.AddAlertFrameSubSystem = function() end
    mockAlertRoot.UpdateAnchors = function() end
    _G.AlertFrame = mockAlertRoot
    _G.EventToastManagerFrame = mockEventToast
    _G.GroupLootContainer = nil
    _G.BNToastFrame = nil
    assert(loadfile("modules/skinning/notifications/alerts.lua"))("QUI", alertEnv.ns)
    local CreateAlertMoverFn = assert(findUp(alertEnv.core.Alerts.Initialize, "CreateAlertMover"))
    local CreateToastMoverFn = assert(findUp(alertEnv.core.Alerts.Initialize, "CreateEventToastMover"))
    CreateAlertMoverFn()
    CreateToastMoverFn()
    local alertHolderFrame = assert(findUp(CreateAlertMoverFn, "alertHolder"))
    local toastHolderFrame = assert(findUp(CreateToastMoverFn, "toastHolder"))
    FlushTimers()

    -- Reflow via AdjustQueuedAnchors & AdjustSimpleAnchors at fractional 0.64px coords
    a1Left, a1Bottom = 200.0, 561.3
    asLeft, asBottom = 200.0, 500.3
    queuedSubSys:AdjustAnchors(alertHolderFrame)
    simpleSubSys:AdjustAnchors(mockAlert1)
    FlushTimers()
    AssertPixelSnapped(mockAlert1, a1Surf, a1Left, a1Bottom, px,
        "AdjustQueuedAnchors re-stack snaps queued alert at 0.64px")
    AssertPixelSnapped(mockSimpleAlert, asSurf, asLeft, asBottom, px,
        "AdjustSimpleAnchors re-stack snaps simple alert at 0.64px")

    -- Indirect QUI_AlertFrameHolder / QUI_EventToastHolder refresh snaps UIParent-parented toasts
    a1Left, a1Bottom = 247.3, 610.3
    etLeft, etBottom = 347.3, 740.3
    alertUIKit.ScheduleRefreshRoundedSurfaces(alertHolderFrame)
    alertUIKit.ScheduleRefreshRoundedSurfaces(toastHolderFrame)
    FlushTimers()
    AssertPixelSnapped(mockAlert1, a1Surf, a1Left, a1Bottom, px,
        "QUI_AlertFrameHolder refresh snaps visible UIParent-parented alert")
    AssertPixelSnapped(mockEventToast, etSurf, etLeft, etBottom, px,
        "QUI_EventToastHolder refresh snaps visible EventToastManagerFrame")

    -- 11f. Behavioral blizzard_mover.lua test: applyFrameSettings snaps moved Blizzard frame
    local bmEnv = dofile("tests/helpers/character_chrome_harness.lua").Build()
    installTimerAndHookMocks()
    bmEnv.core.GetPixelSize = function() return px end
    bmEnv.core.Pixels = function(_, v) return v * px end
    bmEnv.ns.Helpers.IsSecretValue = issecretvalue
    bmEnv.ns.Helpers.GetProfile = function() return bmEnv.core.db.profile end
    bmEnv.ns.Addon = bmEnv.core
    bmEnv.core.db = {
        profile = {
            blizzardMover = {
                enabled = true,
                positionPersistence = "reset",
                frames = {
                    TestMoverPanel = { point = "TOPLEFT", x = 145.3, y = -83.3 },
                },
            },
        },
    }
    assert(Secrets.LoadInstrumented("core/uikit.lua"))("QUI", bmEnv.ns)
    local bmUIKit = bmEnv.ns.UIKit
    assert(loadfile("modules/qol/blizzard_mover.lua"))("QUI", bmEnv.ns)
    local BM = bmEnv.ns.QUI_BlizzardMover
    BM.functions.InitDB()
    local bmFrame = _G.CreateFrame("Frame", "TestMoverPanel", uiP)
    bmFrame:SetSize(400, 300)
    bmFrame:Show()
    local bmLeft, bmBottom = 100.0, 200.0
    bmFrame.GetLeft = function() return bmLeft end
    bmFrame.GetBottom = function() return bmBottom end
    local origBMSP = bmFrame.SetPoint
    bmFrame.SetPoint = function(self, pt, rel, relPt, x, y)
        if type(x) == "number" then bmLeft = x end
        if type(y) == "number" then bmBottom = 1080 + y - 300 end
        return origBMSP(self, pt, rel, relPt, x, y)
    end
    local bmSurf = bmUIKit.CreateRoundedSurface(bmFrame, { radius = 8 })
    InstrumentTexturePoints(bmSurf)
    FlushTimers()
    BM.functions.applyFrameSettings(bmFrame, { id = "TestMoverPanel", name = "TestMoverPanel", group = "other" })
    FlushTimers()
    check("blizzard_mover applyFrameSettings actually moved panel to saved coords",
        math.abs(bmLeft - 145.3) < 1e-6 and math.abs(bmBottom - (1080 - 83.3 - 300)) < 1e-6,
        ("bmLeft=%s bmBottom=%s"):format(tostring(bmLeft), tostring(bmBottom)))
    AssertPixelSnapped(bmFrame, bmSurf, bmLeft, bmBottom, px,
        "blizzard_mover applyFrameSettings snaps restored panel at 0.64px")

    -- 11g. Behavioral QUI_Options/shared.lua CreateScrollableContent test:
    --      0 refreshes on intermediate SmoothScroll ticks, 1 refresh per card at landing;
    --      0 refreshes during native ScrollBar drag, 1 refresh on release!
    local shEnv = dofile("tests/helpers/character_chrome_harness.lua").Build()
    installTimerAndHookMocks()
    shEnv.core.GetPixelSize = function() return px end
    shEnv.core.Pixels = function(_, v) return v * px end
    shEnv.ns.Helpers.IsSecretValue = issecretvalue
    shEnv.ns.L = setmetatable({}, { __index = function(_, k) return k end })
    shEnv.ns.Addon = shEnv.core
    local origQUI = _G.QUI
    _G.QUI = { GUI = { Colors = { scrollThumb = { 1, 1, 1, 0.3 } } } }
    local origCreateFrameSH = _G.CreateFrame
    _G.CreateFrame = function(ft, name, parent, tmpl)
        local f = origCreateFrameSH(ft, name, parent, tmpl)
        if ft == "ScrollFrame" then
            f._vScroll = 0
            f._vRange = 600
            f.GetVerticalScroll = function(self) return self._vScroll end
            f.GetVerticalScrollRange = function(self) return self._vRange end
            f.SetScrollChild = function(self, ch) self._scrollChild = ch end
            f.GetScrollChild = function(self) return self._scrollChild end
            f.SetVerticalScroll = function(self, v)
                self._vScroll = v
                self:Fire("OnVerticalScroll", v)
            end
            local sb = origCreateFrameSH("Slider", nil, f)
            local thumb = origCreateFrameSH("Texture", nil, sb)
            sb.GetThumbTexture = function() return thumb end
            sb._draggingThumb = false
            sb.IsDraggingThumb = function(self) return self._draggingThumb end
            f.ScrollBar = sb
        end
        return f
    end
    shEnv.ns.QUI_SettingsLayoutShared = { BuildNinePointAnchorOptions = function() return {} end }
    assert(Secrets.LoadInstrumented("core/uikit.lua"))("QUI", shEnv.ns)
    local shUIKit = shEnv.ns.UIKit
    assert(loadfile("QUI_Options/shared.lua"))("QUI", shEnv.ns)
    local shParent = _G.CreateFrame("Frame", nil, uiP)
    shParent:SetSize(600, 400)
    shParent:Show()
    local shScroll, shContent = shEnv.ns.QUI_Options.CreateScrollableContent(shParent)
    shScroll:Show()
    shContent:Show()
    shEnv.ns.ApplyScrollWheel(shScroll)
    local shCards, shCardSurfs = {}, {}
    local shRefreshCounts = 0
    for idx = 1, 4 do
        local card = _G.CreateFrame("Frame", nil, shContent)
        card:SetSize(400, 60)
        card:Show()
        card.GetLeft = function() return 100.0 end
        card.GetBottom = function() return 300.0 - idx * 65 + (shScroll._vScroll or 0) end
        local surf = shUIKit.CreateRoundedSurface(card, { radius = 6 })
        InstrumentTexturePoints(surf)
        local origRef = surf.Refresh
        surf.Refresh = function(self)
            shRefreshCounts = shRefreshCounts + 1
            return origRef(self)
        end
        shCards[idx] = card
        shCardSurfs[idx] = surf
    end
    FlushTimers()
    shRefreshCounts = 0
    local ctlSH = shUIKit.GetSmoothScroll(shScroll)
    shScroll.scripts.OnMouseWheel(shScroll, -1)
    local midTicks, midRefreshes = 0, 0
    while ctlSH:IsAnimating() and midTicks < 40 do
        local wasAnimating = ctlSH:IsAnimating()
        ctlSH.driver.scripts.OnUpdate(ctlSH.driver, 0.016)
        FlushTimers()
        if wasAnimating and ctlSH:IsAnimating() then
            midTicks = midTicks + 1
            midRefreshes = midRefreshes + shRefreshCounts
            shRefreshCounts = 0
        end
    end
    check("CreateScrollableContent smooth scroll runs 0 card refreshes across intermediate ticks",
        midTicks >= 2 and midRefreshes == 0,
        ("midTicks=%d midRefreshes=%d"):format(midTicks, midRefreshes))
    check("CreateScrollableContent smooth scroll runs exactly 1 refresh per card at landing",
        shRefreshCounts == 4, ("landingRefreshes=%d"):format(shRefreshCounts))

    -- Native scrollbar thumb drag (exercising nativeScrollDragging without mock IsDraggingThumb):
    -- 0 refreshes during drag ticks, 1 refresh per card on release!
    shRefreshCounts = 0
    shScroll.ScrollBar.IsDraggingThumb = nil
    shScroll.ScrollBar:Fire("OnMouseDown")
    for step = 1, 6 do
        shScroll:SetVerticalScroll(step * 17.3)
        FlushTimers()
    end
    check("CreateScrollableContent native scrollbar drag runs 0 refreshes mid-drag",
        shRefreshCounts == 0, ("dragRefreshes=%d"):format(shRefreshCounts))
    shScroll.ScrollBar:Fire("OnMouseUp")
    FlushTimers()
    check("CreateScrollableContent native scrollbar release refreshes cards once and snaps",
        shRefreshCounts == 4, ("releaseRefreshes=%d"):format(shRefreshCounts))
    AssertPixelSnapped(shCards[1], shCardSurfs[1], shCards[1]:GetLeft(), shCards[1]:GetBottom(), px,
        "CreateScrollableContent card snaps at 0.64px after native scrollbar release")

    -- External scroll write mid-easing (e.g. Blizzard ScrollFrame_OnScrollRangeChanged clamping
    -- when content shrinks): cancels smooth scroll AND still refreshes & snaps rounded surfaces!
    shRefreshCounts = 0
    shScroll.scripts.OnMouseWheel(shScroll, -1)
    ctlSH.driver.scripts.OnUpdate(ctlSH.driver, 0.016)
    FlushTimers()
    check("smooth scroll is actively easing before external interruption",
        ctlSH:IsAnimating() and shRefreshCounts == 0,
        ("anim=%s refs=%d"):format(tostring(ctlSH:IsAnimating()), shRefreshCounts))
    shScroll:SetVerticalScroll(33.3)
    ctlSH.driver.scripts.OnUpdate(ctlSH.driver, 0.016)
    FlushTimers()
    check("external scroll write during easing cancels animation and refreshes cards once",
        (not ctlSH:IsAnimating()) and shRefreshCounts == 4,
        ("anim=%s refs=%d"):format(tostring(ctlSH:IsAnimating()), shRefreshCounts))
    AssertPixelSnapped(shCards[1], shCardSurfs[1], shCards[1]:GetLeft(), shCards[1]:GetBottom(), px,
        "CreateScrollableContent card snaps at 0.64px after external mid-ease scroll write")

    -- Grabbing native scrollbar thumb during active easing cancels animation immediately
    -- (0 mid-drag refreshes even across ticks, 1 refresh per card on MouseUp release)!
    shRefreshCounts = 0
    shScroll.scripts.OnMouseWheel(shScroll, -1)
    ctlSH.driver.scripts.OnUpdate(ctlSH.driver, 0.016)
    FlushTimers()
    shScroll.ScrollBar:Fire("OnMouseDown")
    check("native scrollbar OnMouseDown cancels active smooth-scroll controller",
        not ctlSH:IsAnimating())
    for step = 1, 5 do
        if ctlSH.driver.scripts.OnUpdate then
            ctlSH.driver.scripts.OnUpdate(ctlSH.driver, 0.016)
        end
        shScroll:SetVerticalScroll(10 + step * 13.7)
        FlushTimers()
    end
    check("grabbing native thumb mid-easing runs 0 refreshes before release",
        shRefreshCounts == 0, ("midDragRefs=%d"):format(shRefreshCounts))
    shScroll.ScrollBar:Fire("OnMouseUp")
    FlushTimers()
    check("releasing native thumb grabbed mid-easing refreshes cards once and snaps",
        shRefreshCounts == 4, ("releaseRefs=%d"):format(shRefreshCounts))
    AssertPixelSnapped(shCards[1], shCardSurfs[1], shCards[1]:GetLeft(), shCards[1]:GetBottom(), px,
        "CreateScrollableContent card snaps at 0.64px after mid-ease thumb grab + release")

    -- Instant ScrollTo refreshes cards exactly once (ctl.writing suppresses duplicate OnVerticalScroll refresh)
    shRefreshCounts = 0
    ctlSH:ScrollTo(55.5, true)
    FlushTimers()
    check("instant ScrollTo refreshes cards exactly once without duplicate OnVerticalScroll refresh",
        shRefreshCounts == 4, ("instantRefs=%d"):format(shRefreshCounts))

    -- 11h. Behavioral core/settings/full_surface.lua test:
    --      SetInlinePreviewCollapsed refreshes containing page (via ns.UIKit, not nil UIKit!),
    --      and detached preview OnDragStop + P.Redock() snap panel's rounded card!
    local fsEnv = dofile("tests/helpers/character_chrome_harness.lua").Build()
    installTimerAndHookMocks()
    fsEnv.core.GetPixelSize = function() return px end
    fsEnv.core.Pixels = function(_, v) return v * px end
    fsEnv.ns.Helpers.IsSecretValue = issecretvalue
    fsEnv.ns.L = setmetatable({}, { __index = function(_, k) return k end })
    fsEnv.ns.Addon = fsEnv.core
    assert(Secrets.LoadInstrumented("core/uikit.lua"))("QUI", fsEnv.ns)
    local fsUIKit = fsEnv.ns.UIKit
    assert(loadfile("core/settings/full_surface.lua"))("QUI", fsEnv.ns)
    local FS = fsEnv.ns.Settings.FullSurface
    local pageFrame = _G.CreateFrame("Frame", nil, uiP)
    pageFrame:SetSize(600, 600); pageFrame:Show()
    local inlinePrev = _G.CreateFrame("Frame", nil, pageFrame)
    inlinePrev:SetSize(400, 120); inlinePrev:Show()
    local siblingCard = _G.CreateFrame("Frame", nil, pageFrame)
    siblingCard:SetSize(400, 80); siblingCard:Show()
    local sibLeft, sibBottom = 100.0, 250.0
    siblingCard.GetLeft = function() return sibLeft end
    siblingCard.GetBottom = function() return sibBottom end
    local sibSurf = fsUIKit.CreateRoundedSurface(siblingCard, { radius = 6 })
    InstrumentTexturePoints(sibSurf)
    FlushTimers()
    sibBottom = 369.3
    FS.SetInlinePreviewCollapsed(inlinePrev, true)
    FlushTimers()
    AssertPixelSnapped(siblingCard, sibSurf, sibLeft, sibBottom, px,
        "FullSurface.SetInlinePreviewCollapsed snaps shifted sibling card at 0.64px")

    local fsWin = _G.CreateFrame("Frame", nil, uiP)
    fsWin:SetSize(900, 700); fsWin:Show()
    fsWin.GetLeft = function() return 200.0 end
    fsWin.GetRight = function() return 1100.0 end
    fsWin.GetTop = function() return 900.0 end
    fsWin.GetBottom = function() return 200.0 end
    fsWin.GetCenter = function() return 650.0, 550.0 end
    local fsGui = {
        Colors = {
            bg = { 0.1, 0.1, 0.1, 1 }, border = { 0.3, 0.3, 0.3, 1 },
            accent = { 0.2, 0.8, 0.6, 1 }, accentLight = { 0.4, 0.9, 0.7, 1 },
            text = { 1, 1, 1, 1 }, textMuted = { 0.7, 0.7, 0.7, 1 },
        },
        CreateLabel = function(_, parent, text)
            local lbl = parent:CreateFontString()
            lbl:SetText(text or "")
            lbl.SetJustifyH = function() end
            return lbl
        end,
    }
    local previewObj = FS.CreateDockedPreviewPanel({ window = fsWin, gui = fsGui, title = "TestPreview" })
    previewObj.Show()
    local previewCard = _G.CreateFrame("Frame", nil, previewObj._contentWrapper)
    previewCard:SetSize(200, 40); previewCard:Show()
    local pcLeft, pcBottom = 714.0, 600.0
    previewCard.GetLeft = function() return pcLeft end
    previewCard.GetBottom = function() return pcBottom end
    local pcSurf = fsUIKit.CreateRoundedSurface(previewCard, { radius = 6 })
    InstrumentTexturePoints(pcSurf)
    FlushTimers()
    -- Detached drag stop
    previewObj.header.scripts.OnDragStart(previewObj.header)
    pcLeft, pcBottom = 100.25, 512.3
    previewObj.header.scripts.OnDragStop(previewObj.header)
    FlushTimers()
    AssertPixelSnapped(previewCard, pcSurf, pcLeft, pcBottom, px,
        "FullSurface detached preview OnDragStop snaps filter card at 0.64px")
    -- Redock
    pcLeft, pcBottom = 714.3, 600.3
    previewObj.Redock()
    FlushTimers()
    AssertPixelSnapped(previewCard, pcSurf, pcLeft, pcBottom, px,
        "FullSurface P.Redock() snaps filter card back at 0.64px")

    _G.QUI = origQUI
    _G.CreateFrame = origCreateFrameSH

    -- Restore globals
    _G.ShowUIPanel = origShowUIPanel
    _G.HideUIPanel = origHideUIPanel
    _G.AlertFrame = origAlertFrame
    _G.EventToastManagerFrame = origEventToast
    _G.GroupLootContainer = origGroupLoot
    _G.BNToastFrame = origBNToast
    _G.TalkingHeadFrame = origTalkingHead
    _G.tinsert, _G.tremove = origTinsert, origTremove
    _G.CreateFrame = origCreateFrameLM
    _G.UIParent = origUIParent
    _G.IsShiftKeyDown = origIsShift
    _G.IsControlKeyDown = origIsCtrl
    _G.IsAltKeyDown = origIsAlt
    _G.InCombatLockdown = origInCombat
    _G.hooksecurefunc = origHook
    _G.UpdateUIPanelPositions = origUpdateUI
    _G.UpdateScaleForFitForOpenPanels = origUpdateScaleFit
    _G.GetUIPanel = origGetUIPanel
    px = savedPx
end

_G.C_Timer = origCTimer
Secrets.RestoreSecretStub(restoreSecret)

if failures > 0 then
    print(("FAILED: %d check(s)"):format(failures))
    os.exit(1)
end
print("OK: perf_07_uikit_rounded_test")
