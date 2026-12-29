local ADDON_NAME, ns = ...

local UIKit = {}
ns.UIKit = UIKit

function ns.IsSkinningEnabled()
    local p = _G.QUI and _G.QUI.db and _G.QUI.db.profile
    if not (p and p.skinning) then return true end
    return p.skinning.enabled ~= false
end

local LSM = ns.MediaCache or ns.LSM
local Helpers = ns.Helpers
local DEFAULT_FONT = "Fonts\\FRIZQT__.TTF"

local function CJKFont(fs, p, s, f)
    if ns.Helpers and ns.Helpers.ApplyFontWithFallback then
        ns.Helpers.ApplyFontWithFallback(fs, p, s, f)
    else
        fs:SetFont(p, s, f)
    end
end
local floor = math.floor
local max = math.max
local next = next
local pairs = pairs
local pcall = pcall
local select = select
local type = type
local unpack = unpack or table.unpack
local InCombatLockdown = InCombatLockdown

local scaleRefreshRegistry = (Helpers and Helpers.CreateStateTable and Helpers.CreateStateTable()) or setmetatable({}, { __mode = "k" })
local borderLineState = (Helpers and Helpers.CreateStateTable and Helpers.CreateStateTable()) or setmetatable({}, { __mode = "k" })
local backdropBorderState = (Helpers and Helpers.CreateStateTable and Helpers.CreateStateTable()) or setmetatable({}, { __mode = "k" })
local iconState = (Helpers and Helpers.CreateStateTable and Helpers.CreateStateTable()) or setmetatable({}, { __mode = "k" })
local accentCheckboxState = (Helpers and Helpers.CreateStateTable and Helpers.CreateStateTable()) or setmetatable({}, { __mode = "k" })
local chevronCaretState = (Helpers and Helpers.CreateStateTable and Helpers.CreateStateTable()) or setmetatable({}, { __mode = "k" })
local valueAnimationState = (Helpers and Helpers.CreateStateTable and Helpers.CreateStateTable()) or setmetatable({}, { __mode = "k" })

local DEFAULT_CHECKBOX_COLORS = {
    accent = {0.376, 0.647, 0.980},
    accentHover = {0.506, 0.737, 1.0},
    toggleOff = {0.18, 0.18, 0.20},
}

local GetCore = Helpers.GetCore

local function Round(value)
    return floor((value or 0) + 0.5)
end

local function GetPixelSize(frame)
    local core = GetCore()
    return (core and core.GetPixelSize and core:GetPixelSize(frame)) or 1
end

local function Pixels(value, frame)
    local core = GetCore()
    if core and core.Pixels then
        return core:Pixels(Round(value or 0), frame)
    end
    return Round(value or 0)
end

function UIKit.Pixels(value, frame)
    return Pixels(value, frame)
end

local function SetRegionSizePx(region, widthPixels, heightPixels, contextFrame)
    if not region then return end
    local frame = contextFrame or region
    if widthPixels and heightPixels then
        region:SetSize(Pixels(widthPixels, frame), Pixels(heightPixels, frame))
    elseif widthPixels then
        region:SetWidth(Pixels(widthPixels, frame))
    elseif heightPixels then
        region:SetHeight(Pixels(heightPixels, frame))
    end
end

local function IsSecretProbe(v)
    local fn = Helpers and Helpers.IsSecretValue
    if fn then return fn(v) end
    return issecretvalue ~= nil and issecretvalue(v) or false
end

local function SafeColorChannel(val, fallback)
    if IsSecretProbe(val) then return val end -- @secret-policy: pass-through-secret-value
    if val == nil then return fallback end
    return val
end

local function IsReadableTable(tbl)
    if IsSecretProbe(tbl) then return false end -- @secret-policy: reject-secret-value
    if type(tbl) ~= "table" then return false end
    if canaccesstable and not canaccesstable(tbl) then return false end
    return true
end

local function ApplyColorTexture(texture, r, g, b, a)
    if not texture then return end
    texture:SetColorTexture(
        SafeColorChannel(r, 0),
        SafeColorChannel(g, 0),
        SafeColorChannel(b, 0),
        SafeColorChannel(a, 1)
    )
    UIKit.DisablePixelSnap(texture)
end

local function ApplyBorderLineColor(edges, color)
    if not edges or not color then return end
    local r, g, b, a = color[1], color[2], color[3], SafeColorChannel(color[4], 1)
    for _, line in pairs(edges) do
        ApplyColorTexture(line, r, g, b, a)
    end
end

UIKit._buildEdgeTexturesCount = 0
local function BuildEdgeTextures(frame, store, opts)
    local layer = (opts and opts.layer) or "BORDER"
    local subLevel = opts and opts.subLevel
    store.top = frame:CreateTexture(nil, layer, nil, subLevel)
    store.bottom = frame:CreateTexture(nil, layer, nil, subLevel)
    store.left = frame:CreateTexture(nil, layer, nil, subLevel)
    store.right = frame:CreateTexture(nil, layer, nil, subLevel)
    UIKit._buildEdgeTexturesCount = UIKit._buildEdgeTexturesCount + 1
    return store
end

local function RefreshBorderLines(frame)
    local state = borderLineState[frame]
    if not state or not state.edges then return end

    if state.hidden or (state.sizePixels or 0) <= 0 then
        for _, line in pairs(state.edges) do
            line:Hide()
        end
        return
    end

    local size = max(GetPixelSize(frame), Pixels(state.sizePixels or 1, frame))
    local color = state.color or { 0, 0, 0, 1 }
    local top = state.edges.top
    local bottom = state.edges.bottom
    local left = state.edges.left
    local right = state.edges.right
    local ca = SafeColorChannel(color[4], 1)

    top:ClearAllPoints()
    top:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, 0)
    top:SetPoint("TOPRIGHT", frame, "TOPRIGHT", 0, 0)
    top:SetHeight(size)
    ApplyColorTexture(top, color[1], color[2], color[3], ca)

    bottom:ClearAllPoints()
    bottom:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", 0, 0)
    bottom:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", 0, 0)
    bottom:SetHeight(size)
    ApplyColorTexture(bottom, color[1], color[2], color[3], ca)

    left:ClearAllPoints()
    left:SetPoint("TOPLEFT", top, "BOTTOMLEFT", 0, 0)
    left:SetPoint("BOTTOMLEFT", bottom, "TOPLEFT", 0, 0)
    left:SetWidth(size)
    ApplyColorTexture(left, color[1], color[2], color[3], ca)

    right:ClearAllPoints()
    right:SetPoint("TOPRIGHT", top, "BOTTOMRIGHT", 0, 0)
    right:SetPoint("BOTTOMRIGHT", bottom, "TOPRIGHT", 0, 0)
    right:SetWidth(size)
    ApplyColorTexture(right, color[1], color[2], color[3], ca)

    for _, line in pairs(state.edges) do
        line:Show()
    end
end

local function ForgetBorderLineState(frame)
    borderLineState[frame] = nil
    local callbacks = scaleRefreshRegistry[frame]
    if callbacks then
        callbacks.borderLines = nil
    end
end

local function ApplyBackdropBorderLayout(borderFrame)
    local state = backdropBorderState[borderFrame]
    if not state or not state.parent then return end

    if state.hidden or (state.sizePixels or 0) <= 0 then
        borderFrame:Hide()
    else
        borderFrame:Show()
    end

    UIKit.SetInsetPointsPx(
        borderFrame,
        state.parent,
        -(state.sizePixels or 1),
        -(state.sizePixels or 1),
        -(state.sizePixels or 1),
        -(state.sizePixels or 1)
    )

    local color = state.color or { 0, 0, 0, 1 }
    UIKit.UpdateBorderLines(
        borderFrame,
        state.sizePixels or 1,
        color[1],
        color[2],
        color[3],
        color[4] or 1,
        state.hidden
    )
end

local function ApplyBackdropBorderState(borderFrame)
    local state = backdropBorderState[borderFrame]
    if not state then return end
    ApplyBackdropBorderLayout(borderFrame)
end

local function RefreshIconLayout(iconFrame)
    local state = iconState[iconFrame]
    if not state then return end

    UIKit.SetSizePx(iconFrame, state.sizePixels or 0, state.sizePixels or 0)

    if state.borderTexture then
        state.borderTexture:SetAllPoints(iconFrame)
        ApplyColorTexture(state.borderTexture, unpack(state.color or { 0, 0, 0, 1 }))
    end

    if state.texture then
        UIKit.SetInsetPointsPx(state.texture, iconFrame, state.borderSizePixels or 1)
        local core = GetCore()
        if core and core.ApplyPixelSnapping then
            core:ApplyPixelSnapping(state.texture)
        end
    end
end

function UIKit.UpdateIconLayout(iconFrame, sizePixels, borderSizePixels, r, g, b, a)
    if not iconFrame then
        return
    end

    local state = iconState[iconFrame]
    if not state then
        if sizePixels then
            UIKit.SetSizePx(iconFrame, sizePixels, sizePixels)
        end
        return
    end

    if sizePixels then
        state.sizePixels = sizePixels
    end
    if borderSizePixels then
        state.borderSizePixels = borderSizePixels
    end
    if r ~= nil or g ~= nil or b ~= nil or a ~= nil then
        local color = state.color
        if not color then
            color = {}
            state.color = color
        end
        color[1] = r or color[1] or 0
        color[2] = g or color[2] or 0
        color[3] = b or color[3] or 0
        color[4] = a or color[4] or 1
    end

    RefreshIconLayout(iconFrame)
end

local function RefreshAccentCheckboxLayout(checkbox)
    local state = accentCheckboxState[checkbox]
    if not state then return end

    UIKit.SetSizePx(checkbox, state.sizePixels or 25, state.sizePixels or 25)

    if checkbox.mark then
        local markSize = (state.sizePixels or 25) * 1.4
        UIKit.SetSizePx(checkbox.mark, markSize, markSize)
        UIKit.SetPointPx(checkbox.mark, "CENTER", checkbox, "CENTER", 0, 0)
    end
end

local function RefreshChevronCaretLayout(caret)
    local state = chevronCaretState[caret]
    if not state or not caret or not caret.line1 or not caret.line2 then return end

    UIKit.SetSizePx(caret, state.sizePixels or 10, state.sizePixels or 10)
    UIKit.SetPointPx(
        caret,
        state.point or "RIGHT",
        state.relativeTo or state.parent,
        state.relativePoint or state.point or "RIGHT",
        state.xPixels or 0,
        state.yPixels or 0
    )

    SetRegionSizePx(caret.line1, state.lineWidthPixels or 6, state.lineHeightPixels or 1, caret)
    SetRegionSizePx(caret.line2, state.lineWidthPixels or 6, state.lineHeightPixels or 1, caret)

    if state.expanded then
        caret.line1:SetRotation(math.rad(-45))
        caret.line1:ClearAllPoints()
        UIKit.SetPointPx(caret.line1, "CENTER", caret, "CENTER", -2, 0)

        caret.line2:SetRotation(math.rad(45))
        caret.line2:ClearAllPoints()
        UIKit.SetPointPx(caret.line2, "CENTER", caret, "CENTER", 2, 0)
    else
        local collapsedDirection = state.collapsedDirection or "left"
        if collapsedDirection == "right" then
            caret.line1:SetRotation(math.rad(-45))
            caret.line1:ClearAllPoints()
            UIKit.SetPointPx(caret.line1, "CENTER", caret, "CENTER", 1, 2)

            caret.line2:SetRotation(math.rad(45))
            caret.line2:ClearAllPoints()
            UIKit.SetPointPx(caret.line2, "CENTER", caret, "CENTER", 1, -2)
        else
            caret.line1:SetRotation(math.rad(45))
            caret.line1:ClearAllPoints()
            UIKit.SetPointPx(caret.line1, "CENTER", caret, "CENTER", -1, 2)

            caret.line2:SetRotation(math.rad(-45))
            caret.line2:ClearAllPoints()
            UIKit.SetPointPx(caret.line2, "CENTER", caret, "CENTER", -1, -2)
        end
    end

    local color = state.color or { 1, 1, 1, 1 }
    ApplyColorTexture(caret.line1, color[1], color[2], color[3], color[4] or 1)
    ApplyColorTexture(caret.line2, color[1], color[2], color[3], color[4] or 1)
end

function UIKit.RegisterScaleRefresh(owner, key, refreshFn)
    if not owner then return end
    if type(key) == "function" and refreshFn == nil then
        refreshFn = key
        key = refreshFn
    end
    if type(refreshFn) ~= "function" then return end

    local callbacks = scaleRefreshRegistry[owner]
    if not callbacks then
        callbacks = {}
        scaleRefreshRegistry[owner] = callbacks
    end
    callbacks[key or refreshFn] = refreshFn
end

function UIKit.RefreshScaleBoundWidgets()
    for owner, callbacks in pairs(scaleRefreshRegistry) do
        for _, refreshFn in pairs(callbacks) do
            ns.SafeCall("bulkhead", refreshFn, owner)
        end
    end
end

local function RefreshSubtreePixelBorders(frame)
    if borderLineState[frame] then
        local ok = ns.SafeCall("bulkhead", RefreshBorderLines, frame)
        if not ok then ForgetBorderLineState(frame) end
    end
    if backdropBorderState[frame] then
        ns.SafeCall("bulkhead", ApplyBackdropBorderLayout, frame)
    end
    if frame.GetChildren then
        for _, child in ipairs({ frame:GetChildren() }) do
            RefreshSubtreePixelBorders(child)
        end
    end
end

function UIKit.RefreshPixelBorders(root)
    if root then
        RefreshSubtreePixelBorders(root)
        return
    end
    local failedBorderFrames
    for frame in pairs(borderLineState) do
        local ok = ns.SafeCall("bulkhead", RefreshBorderLines, frame)
        if not ok then
            failedBorderFrames = failedBorderFrames or {}
            failedBorderFrames[#failedBorderFrames + 1] = frame
        end
    end
    if failedBorderFrames then
        for i = 1, #failedBorderFrames do
            ForgetBorderLineState(failedBorderFrames[i])
        end
    end
    for borderFrame in pairs(backdropBorderState) do
        ApplyBackdropBorderLayout(borderFrame)
    end
end

local queuedScaleRefreshTicks = 0
local scaleRefreshFrame

local function RunQueuedScaleRefresh()
    UIKit.RefreshScaleBoundWidgets()
    UIKit.RefreshPixelBorders()
end

local function OnScaleRefreshUpdate(self)
    RunQueuedScaleRefresh()
    queuedScaleRefreshTicks = queuedScaleRefreshTicks - 1
    if queuedScaleRefreshTicks <= 0 then
        self:SetScript("OnUpdate", nil)
        if self.Hide then self:Hide() end
    end
end

function UIKit.QueueScaleRefresh(ticks)
    ticks = max(Round(ticks or 1), 1)

    if type(CreateFrame) ~= "function" then
        RunQueuedScaleRefresh()
        return
    end

    queuedScaleRefreshTicks = max(queuedScaleRefreshTicks, ticks)
    if not scaleRefreshFrame then
        scaleRefreshFrame = CreateFrame("Frame")
        if scaleRefreshFrame.Hide then scaleRefreshFrame:Hide() end
    end

    scaleRefreshFrame:SetScript("OnUpdate", OnScaleRefreshUpdate)
    if scaleRefreshFrame.Show then scaleRefreshFrame:Show() end
end

local animationDriver
local activeValueAnimationOwners = {}
local animEntryPool = {}

local function RecycleAnimEntry(entry)
    entry.onUpdate = nil
    entry.onFinish = nil
    if #animEntryPool < 32 then
        animEntryPool[#animEntryPool + 1] = entry
    end
end

local animTickState = { owners = {}, keys = {}, states = {}, gens = {}, inTick = false }

local function ParkAnimationDriverIfIdle()
    if not animTickState.inTick and animationDriver and not next(activeValueAnimationOwners) then
        animationDriver:SetScript("OnUpdate", nil)
        if animationDriver.Hide then animationDriver:Hide() end
    end
end

local function AnimationDriverOnUpdate(self, elapsed)
    local owners = animTickState.owners
    local keys = animTickState.keys
    local snapStates = animTickState.states
    local snapGens = animTickState.gens
    local totalCount = 0
    -- Snapshot EVERY pending (owner, key, state, gen) across all active owners
    -- BEFORE invoking any callbacks so same-owner or cross-owner replacements
    -- started during a callback never advance prematurely within this tick.
    for owner, states in pairs(activeValueAnimationOwners) do
        for key, st in pairs(states) do
            totalCount = totalCount + 1
            owners[totalCount] = owner
            keys[totalCount] = key
            snapStates[totalCount] = st
            snapGens[totalCount] = st.gen
        end
    end

    animTickState.inTick = true
    for i = 1, totalCount do
        local owner = owners[i]
        local key = keys[i]
        local snapState = snapStates[i]
        local snapGen = snapGens[i]
        owners[i] = nil
        keys[i] = nil
        snapStates[i] = nil
        snapGens[i] = nil

        local states = activeValueAnimationOwners[owner]
        local state = states and states[key]
        if state and state == snapState and state.gen == snapGen then
            state.elapsed = math.min((state.elapsed or 0) + elapsed, state.duration)
            local progress = (state.duration > 0) and (state.elapsed / state.duration) or 1
            local value = state.fromValue + ((state.toValue - state.fromValue) * progress)
            if state.onUpdate then
                ns.SafeCall("bulkhead", state.onUpdate, owner, value, progress)
            end
            if states[key] == state and state.gen == snapGen and progress >= 1 then
                states[key] = nil
                if not next(states) then
                    activeValueAnimationOwners[owner] = nil
                end
                if state.onFinish then
                    ns.SafeCall("bulkhead", state.onFinish, owner, state.toValue)
                end
                RecycleAnimEntry(state)
            elseif not next(states) then
                activeValueAnimationOwners[owner] = nil
            end
        end
    end
    animTickState.inTick = false

    if not next(activeValueAnimationOwners) then
        self:SetScript("OnUpdate", nil)
        if self.Hide then self.Hide(self) end
    end
end

local function EnsureAnimationDriver()
    if animationDriver then return animationDriver end
    animationDriver = CreateFrame("Frame")
    if animationDriver.Hide then animationDriver:Hide() end
    return animationDriver
end

function UIKit.CancelValueAnimation(owner, key)
    local states = owner and valueAnimationState[owner]
    if not states then return end
    local animKey = key or "default"
    local state = states[animKey]
    if state then
        states[animKey] = nil
        RecycleAnimEntry(state)
    end
    if not next(states) then
        activeValueAnimationOwners[owner] = nil
    end
    ParkAnimationDriverIfIdle()
end

function UIKit.AnimateValue(owner, key, options)
    if not owner or type(options) ~= "table" then return end
    if type(options.onUpdate) ~= "function" then return end

    local animKey = key or "default"
    local states = valueAnimationState[owner]
    if not states then
        states = {}
        valueAnimationState[owner] = states
    end

    local state = states[animKey]
    if not state then
        local poolSize = #animEntryPool
        if poolSize > 0 then
            state = animEntryPool[poolSize]
            animEntryPool[poolSize] = nil
        else
            state = {}
        end
        states[animKey] = state
    end

    state.fromValue = options.fromValue or 0
    state.toValue = options.toValue or 0
    state.duration = math.max(0, options.duration or 0.16)
    state.elapsed = 0
    state.onUpdate = options.onUpdate
    state.onFinish = options.onFinish
    state.gen = (state.gen or 0) + 1
    activeValueAnimationOwners[owner] = states

    ns.SafeCall("bulkhead", options.onUpdate, owner, options.fromValue or 0, 0)
    if next(activeValueAnimationOwners) then
        local driver = EnsureAnimationDriver()
        driver:SetScript("OnUpdate", AnimationDriverOnUpdate)
        if driver.Show then driver:Show() end
    end
end

-- ---------------------------------------------------------------------------
-- Smooth scroll + scrollbar
-- ---------------------------------------------------------------------------
-- One controller per ScrollFrame. Wheel notches accumulate on a shared target
-- and an OnUpdate driver eases the offset toward it
-- (cur += (target - cur) * min(1, SPEED * elapsed)); inside SNAP of the target
-- it lands exactly and the driver hides. Interim writes round toward the
-- target on the physical pixel grid so the final frames approach
-- monotonically (no bounce), and the resting target is pixel-snapped so
-- content is crisp at rest. Programmatic jumps (ScrollTo) share the same
-- target, so section chips and the wheel never fight over the offset.
-- Drag / click-to-jump on the scrollbar cancel the easing and write directly.
local SMOOTH_SCROLL_SPEED = 12   -- 1/s lerp rate, roughly an 83 ms time constant
local SMOOTH_SCROLL_SNAP = 0.3   -- scroll units: land exactly inside this band
local DEFAULT_SCROLL_THUMB = { 1, 1, 1, 0.27 }
local DEFAULT_SCROLL_TRACK = { 1, 1, 1, 0.02 }
local smoothScrollState = (Helpers and Helpers.CreateStateTable and Helpers.CreateStateTable()) or setmetatable({}, { __mode = "k" })
local smoothScrollDriverOwner = (Helpers and Helpers.CreateStateTable and Helpers.CreateStateTable()) or setmetatable({}, { __mode = "k" })
local scrollBarRegistry = (Helpers and Helpers.CreateStateTable and Helpers.CreateStateTable()) or setmetatable({}, { __mode = "k" })
local scrollBarAccentHooked = false

local pendingRoundedRefreshes = {
    roots = setmetatable({}, { __mode = "k" }),
    listeners = setmetatable({}, { __mode = "k" }),
    snap = {},
    armed = false,
}

function UIKit.RegisterRoundedRefreshListener(frame, callback)
    if not IsReadableTable(frame) then return end
    pendingRoundedRefreshes.listeners[frame] = (type(callback) == "function") and callback or nil
end

local function RefreshRoundedSurfaceChildren(ok, ...)
    if ok ~= true then return end
    for i = 1, select("#", ...) do
        local child = select(i, ...)
        if IsReadableTable(child) then
            UIKit.RefreshRoundedSurfaces(child)
        end
    end
end

function UIKit.RefreshRoundedSurfaces(root)
    if not IsReadableTable(root) then return end
    local okForb, forb = ns.SafeCallMethodIfPresent("secret-probe", root, "IsForbidden")
    if okForb == false then return end
    if okForb == true and (IsSecretProbe(forb) or forb) then return end -- @secret-policy: reject-secret-value
    local listener = pendingRoundedRefreshes.listeners[root]
    if listener then
        ns.SafeCall("bulkhead", listener)
    end
    local okShown, shown = ns.SafeCallMethodIfPresent("secret-probe", root, "IsShown")
    if okShown == false then return end
    if okShown == true and (IsSecretProbe(shown) or not shown) then return end -- @secret-policy: reject-secret-value
    local surface = rawget(root, "_quiRoundedSurface")
    if IsReadableTable(surface) and surface.shown and surface.Refresh then
        ns.SafeCallMethod("bulkhead", surface, "Refresh")
    end
    RefreshRoundedSurfaceChildren(ns.SafeCallMethodIfPresent("secret-probe", root, "GetChildren"))
end

local function FlushPendingRoundedRefreshes()
    pendingRoundedRefreshes.armed = false
    local roots = pendingRoundedRefreshes.roots
    local snap = pendingRoundedRefreshes.snap
    local count = 0
    for root in pairs(roots) do
        count = count + 1
        snap[count] = root
        roots[root] = nil
    end
    for i = 1, count do
        local root = snap[i]
        snap[i] = nil
        UIKit.RefreshRoundedSurfaces(root)
    end
end

function UIKit.ScheduleRefreshRoundedSurfaces(root)
    if not IsReadableTable(root) then return end
    local timer = _G.C_Timer
    if timer and timer.After then
        pendingRoundedRefreshes.roots[root] = true
        if not pendingRoundedRefreshes.armed then
            pendingRoundedRefreshes.armed = true
            timer.After(0, FlushPendingRoundedRefreshes)
        end
    else
        UIKit.RefreshRoundedSurfaces(root)
    end
end

if type(_G.hooksecurefunc) == "function" then
    local panelSlots = { "left", "center", "right", "doublewide" }
    local function ScheduleOpenUIPanelsRefresh(currentFrame)
        if IsReadableTable(currentFrame) then
            UIKit.ScheduleRefreshRoundedSurfaces(currentFrame)
        end
        local getPanel = _G.GetUIPanel
        if type(getPanel) == "function" then
            for i = 1, #panelSlots do
                local panel = getPanel(panelSlots[i])
                if IsReadableTable(panel) then
                    UIKit.ScheduleRefreshRoundedSurfaces(panel)
                end
            end
        end
    end
    if type(_G.UpdateUIPanelPositions) == "function" then
        _G.hooksecurefunc("UpdateUIPanelPositions", ScheduleOpenUIPanelsRefresh)
    end
    if type(_G.UpdateScaleForFitForOpenPanels) == "function" then
        _G.hooksecurefunc("UpdateScaleForFitForOpenPanels", ScheduleOpenUIPanelsRefresh)
    end
    if type(_G.ShowUIPanel) == "function" then
        _G.hooksecurefunc("ShowUIPanel", function() ScheduleOpenUIPanelsRefresh() end)
    end
    if type(_G.HideUIPanel) == "function" then
        _G.hooksecurefunc("HideUIPanel", function() ScheduleOpenUIPanelsRefresh() end)
    end
end

local function RefreshScrollChildRoundedSurfaces(scrollFrame)
    if not IsReadableTable(scrollFrame) then return end
    local okForb, forb = ns.SafeCallMethodIfPresent("secret-probe", scrollFrame, "IsForbidden")
    if okForb == false then return end
    if okForb == true and (IsSecretProbe(forb) or forb) then return end -- @secret-policy: reject-secret-value
    local okShown, shown = ns.SafeCallMethodIfPresent("secret-probe", scrollFrame, "IsShown")
    if okShown == false then return end
    if okShown == true and (IsSecretProbe(shown) or not shown) then return end -- @secret-policy: reject-secret-value
    local okChild, child = ns.SafeCallMethodIfPresent("secret-probe", scrollFrame, "GetScrollChild")
    if okChild == true and IsReadableTable(child) then
        UIKit.RefreshRoundedSurfaces(child)
    end
end

local function OnSmoothScrollTick(driver, elapsed)
    local ctl = smoothScrollDriverOwner[driver]
    if ctl then ctl:Tick(elapsed) end
end

local function OnSmoothScrollWheel(scrollFrame, delta)
    local ctl = smoothScrollState[scrollFrame]
    if ctl then ctl:OnWheel(delta) end
end

local function OnSmoothScrollHide(scrollFrame)
    local ctl = smoothScrollState[scrollFrame]
    if ctl then ctl:Cancel() end
end

local function OnSmoothScrollRangeChanged(scrollFrame)
    local ctl = smoothScrollState[scrollFrame]
    if ctl then ctl:Refresh() end
end

local function SafeNumber(value, fallback)
    if Helpers and Helpers.SafeToNumber then
        return Helpers.SafeToNumber(value, fallback or 0)
    end
    return tonumber(value) or fallback or 0
end

local function ScrollPixelSize(frame)
    local px = SafeNumber(GetPixelSize(frame), 1)
    if px <= 0 then return 1 end
    return px
end

-- Range/offset reads go through SafeCall: GetVerticalScrollRange can throw on
-- a forbidden frame and either value can come back secret, and a controller
-- must never abort mid-tick.
local function ReadScrollRange(scrollFrame, getRange)
    local ok, range
    if getRange then
        ok, range = ns.SafeCall("secret-probe", getRange, scrollFrame)
    else
        ok, range = ns.SafeCallMethod("secret-probe", scrollFrame, "GetVerticalScrollRange")
    end
    if not ok then return 0 end
    range = SafeNumber(range, 0)
    if range < 0 then return 0 end
    return range
end

local function ReadScrollOffset(scrollFrame)
    local ok, cur = ns.SafeCallMethod("secret-probe", scrollFrame, "GetVerticalScroll")
    if not ok then return 0 end
    return SafeNumber(cur, 0)
end

local SmoothScroll = {}
SmoothScroll.__index = SmoothScroll

-- Range snapped DOWN to the pixel grid so a pixel-snapped target can never sit
-- above the reachable maximum.
function SmoothScroll:PixelRange()
    local px = ScrollPixelSize(self.frame)
    return floor(ReadScrollRange(self.frame, self.getRange) / px) * px, px
end

function SmoothScroll:Write(value, settled)
    self.lastWrite = value
    self.writing = true
    self.frame:SetVerticalScroll(value)
    self.writing = nil
    local listeners = self.listeners
    for i = 1, #listeners do
        ns.SafeCall("bulkhead", listeners[i], self.frame, value, settled)
    end
end

function SmoothScroll:Cancel()
    self.target = nil
    self.active = false
    self.lastWrite = nil
    self.driver:SetScript("OnUpdate", nil)
    self.driver:Hide()
end

function SmoothScroll:IsAnimating()
    return self.active
end

-- In-flight target while animating, else the settled offset. Synchronous
-- readers that used to poll GetVerticalScroll after a wheel event read this.
function SmoothScroll:GetTarget()
    return self.target or ReadScrollOffset(self.frame)
end

function SmoothScroll:GetOffset()
    return ReadScrollOffset(self.frame)
end

function SmoothScroll:ScrollTo(value, instant, skipSurfaceRefresh)
    local range, px = self:PixelRange()
    value = floor(SafeNumber(value, 0) / px + 0.5) * px
    if value > range then value = range end
    if value < 0 then value = 0 end
    if instant then
        self:Cancel()
        self:Write(value, true)
        if not skipSurfaceRefresh then
            RefreshScrollChildRoundedSurfaces(self.frame)
        end
        return value
    end
    self.target = value
    if not self.active then
        self.active = true
        self.lastWrite = nil   -- fresh start: the first tick reads the live offset
        self.driver:SetScript("OnUpdate", OnSmoothScrollTick)
        self.driver:Show()
    end
    return value
end

function SmoothScroll:ScrollBy(delta, instant)
    return self:ScrollTo(self:GetTarget() + SafeNumber(delta, 0), instant)
end

function SmoothScroll:OnWheel(delta)
    delta = SafeNumber(delta, 0)
    if delta == 0 then return end
    if ReadScrollRange(self.frame, self.getRange) <= 0 then return end
    local value = self:GetTarget() - delta * self.step
    local snap = self.snap
    if snap and snap > 0 then
        value = floor(value / snap + 0.5) * snap
    end
    self:ScrollTo(value, false)
end

function SmoothScroll:Tick(elapsed)
    local target = self.target
    if not target then
        self:Cancel()
        return
    end
    local range, px = self:PixelRange()
    if target > range then target = range end
    if target < 0 then target = 0 end
    self.target = target
    local cur = ReadScrollOffset(self.frame)
    -- Someone else moved the frame since our last write (a template
    -- scrollbar drag, a direct SetVerticalScroll): they own the offset now.
    local lastWrite = self.lastWrite
    if lastWrite and (cur - lastWrite > SMOOTH_SCROLL_SNAP or lastWrite - cur > SMOOTH_SCROLL_SNAP) then
        self:Cancel()
        return
    end
    local diff = target - cur
    if diff > -SMOOTH_SCROLL_SNAP and diff < SMOOTH_SCROLL_SNAP then
        self:Land(target)
        return
    end
    local rate = SMOOTH_SCROLL_SPEED * SafeNumber(elapsed, 0)
    if rate > 1 then rate = 1 end
    local nxt = cur + diff * rate
    if diff > 0 then
        nxt = math.ceil(nxt / px) * px
        if nxt > target then nxt = target end
    else
        nxt = floor(nxt / px) * px
        if nxt < target then nxt = target end
    end
    if nxt == cur then nxt = target end
    if nxt == target then
        self:Land(target)
        return
    end
    self:Write(nxt, false)
end

-- Final write while still flagged animating (OnVerticalScroll hooks can tell
-- a settle from a foreign write), then stop unless a listener re-targeted.
function SmoothScroll:Land(target)
    self:Write(target, true)
    if self.target == target then
        self:Cancel()
        RefreshScrollChildRoundedSurfaces(self.frame)
    end
end

-- Content changed: keep an in-flight target inside the new range, or pull a
-- settled offset back in if the content shrank underneath it.
function SmoothScroll:Refresh()
    local range = self:PixelRange()
    if self.target then
        if self.target > range then self.target = range end
        return
    end
    if ReadScrollOffset(self.frame) > range then
        self:ScrollTo(range, true)
    end
end

function SmoothScroll:AddListener(fn)
    if type(fn) ~= "function" then return end
    local listeners = self.listeners
    for i = 1, #listeners do
        if listeners[i] == fn then return end
    end
    listeners[#listeners + 1] = fn
end

function SmoothScroll:RemoveListener(fn)
    local listeners = self.listeners
    for i = #listeners, 1, -1 do
        if listeners[i] == fn then table.remove(listeners, i) end
    end
end

function SmoothScroll:Configure(opts)
    if type(opts) ~= "table" then return end
    if opts.step then self.step = SafeNumber(opts.step, self.step) end
    if opts.snap ~= nil then self.snap = opts.snap end
    if opts.getRange ~= nil then self.getRange = opts.getRange end
    if opts.onPosition then self:AddListener(opts.onPosition) end
end

function UIKit.GetSmoothScroll(scrollFrame)
    return scrollFrame and smoothScrollState[scrollFrame] or nil
end

-- opts: step (scroll units per wheel notch, default 60), snap (round wheel
-- targets to this grid, e.g. one sidebar tile), getRange(scrollFrame) (custom
-- range for frames whose native range lies, e.g. multi-line EditBox children),
-- onPosition(scrollFrame, offset, settled) (fires on every write).
-- Attach AFTER any SetScript("OnScrollRangeChanged"/"OnHide") on the frame:
-- the controller hooks those and a later SetScript would drop the hooks.
function UIKit.AttachSmoothScroll(scrollFrame, opts)
    if not scrollFrame then return nil end
    local existing = smoothScrollState[scrollFrame]
    if existing then
        existing:Configure(opts)
        return existing
    end
    opts = opts or {}
    local ctl = setmetatable({
        frame = scrollFrame,
        step = SafeNumber(opts.step, 60),
        snap = opts.snap,
        getRange = opts.getRange,
        listeners = {},
        target = nil,
        active = false,
    }, SmoothScroll)
    if type(opts.onPosition) == "function" then
        ctl.listeners[1] = opts.onPosition
    end

    -- Child of the scroll frame: a hidden parent stops the OnUpdate for free,
    -- and the OnHide hook below drops the stale target so a re-show does not
    -- resume an old animation.
    local driver = CreateFrame("Frame", nil, scrollFrame)
    driver:Hide()
    smoothScrollDriverOwner[driver] = ctl
    driver:SetScript("OnUpdate", OnSmoothScrollTick)
    ctl.driver = driver

    scrollFrame:EnableMouseWheel(true)
    scrollFrame:SetScript("OnMouseWheel", OnSmoothScrollWheel)
    scrollFrame:HookScript("OnHide", OnSmoothScrollHide)
    scrollFrame:HookScript("OnScrollRangeChanged", OnSmoothScrollRangeChanged)

    smoothScrollState[scrollFrame] = ctl
    return ctl
end

local function EnsureScrollBarAccentHook()
    if scrollBarAccentHooked then return end
    local gui = QUI and QUI.GUI
    if not (gui and gui.OnAccentChanged) then return end
    scrollBarAccentHooked = true
    gui:OnAccentChanged(function()
        for bar in pairs(scrollBarRegistry) do
            bar:Retint()
        end
    end)
end

-- Thin scrollbar: 4 px track (scrollTrack), proportional thumb (scrollThumb,
-- min 30 px), 16 px invisible hit button centred on the track for drag and
-- click-to-jump (both cancel easing), hidden while content fits, no arrows.
-- opts: parent (default scrollFrame), anchor (default scrollFrame), offsetX
-- (track right edge vs anchor right edge), insetTop/insetBottom, width,
-- hitWidth, minThumb, getRange (mirror the controller's), frameLevel.
-- Attach AFTER the frame's own SetScript("OnSizeChanged"/"OnVerticalScroll").
function UIKit.CreateScrollBar(scrollFrame, opts)
    if not scrollFrame then return nil end
    opts = opts or {}
    local parent = opts.parent or scrollFrame
    local anchor = opts.anchor or scrollFrame
    local width = opts.width or 4
    local hitWidth = opts.hitWidth or 16
    local minThumb = opts.minThumb or 30
    local offsetX = opts.offsetX or 0
    local insetTop = opts.insetTop or 0
    local insetBottom = opts.insetBottom or 0
    local getRange = opts.getRange
    local baseLevel = opts.frameLevel or (SafeNumber(parent:GetFrameLevel(), 0) + 5)

    local track = CreateFrame("Frame", nil, parent)
    track:SetWidth(width)
    track:SetPoint("TOPRIGHT", anchor, "TOPRIGHT", offsetX, -insetTop)
    track:SetPoint("BOTTOMRIGHT", anchor, "BOTTOMRIGHT", offsetX, insetBottom)
    track:SetFrameLevel(baseLevel)
    track:Hide()

    local trackBg = track:CreateTexture(nil, "BACKGROUND")
    trackBg:SetAllPoints()

    local thumb = CreateFrame("Frame", nil, track)
    thumb:SetWidth(width)
    thumb:SetHeight(minThumb)
    thumb:SetPoint("TOP", track, "TOP", 0, 0)
    thumb:SetFrameLevel(baseLevel + 1)

    local thumbTex = thumb:CreateTexture(nil, "ARTWORK")
    thumbTex:SetAllPoints()

    local hit = CreateFrame("Button", nil, parent)
    hit:SetWidth(hitWidth)
    local hitOffset = offsetX + (hitWidth - width) / 2
    hit:SetPoint("TOPRIGHT", anchor, "TOPRIGHT", hitOffset, -insetTop)
    hit:SetPoint("BOTTOMRIGHT", anchor, "BOTTOMRIGHT", hitOffset, insetBottom)
    hit:SetFrameLevel(baseLevel + 2)
    hit:EnableMouse(true)
    -- Own the drag so a movable popup underneath does not StartMoving.
    hit:RegisterForDrag("LeftButton")
    hit:SetScript("OnDragStart", function() end)
    hit:SetScript("OnDragStop", function() end)
    hit:Hide()

    local bar = {
        scrollFrame = scrollFrame,
        track = track,
        thumb = thumb,
        hit = hit,
        trackTexture = trackBg,
        thumbTexture = thumbTex,
    }
    local dragging = false
    local dragStartY, dragStartScroll = 0, 0

    local function Range()
        return ReadScrollRange(scrollFrame, getRange)
    end

    function bar:Retint()
        local C = QUI and QUI.GUI and QUI.GUI.Colors
        local th = (C and C.scrollThumb) or DEFAULT_SCROLL_THUMB
        local tr = (C and C.scrollTrack) or DEFAULT_SCROLL_TRACK
        ApplyColorTexture(thumbTex, th[1], th[2], th[3], th[4] or DEFAULT_SCROLL_THUMB[4])
        ApplyColorTexture(trackBg, tr[1], tr[2], tr[3], tr[4] or DEFAULT_SCROLL_TRACK[4])
    end

    function bar:IsDragging()
        return dragging
    end

    -- Returns true when the bar is showing (content overflows).
    function bar:Update()
        local range = Range()
        local visH = SafeNumber(scrollFrame:GetHeight(), 0)
        if range <= 0 or visH <= 0 then
            track:Hide()
            hit:Hide()
            return false
        end
        track:Show()
        hit:Show()
        local trackH = SafeNumber(track:GetHeight(), 0)
        if trackH <= 0 then return true end
        local px = ScrollPixelSize(track)
        local thumbH = max(minThumb, trackH * visH / (visH + range))
        if thumbH > trackH then thumbH = trackH end
        thumbH = floor(thumbH / px + 0.5) * px
        local ratio = ReadScrollOffset(scrollFrame) / range
        if ratio < 0 then ratio = 0 elseif ratio > 1 then ratio = 1 end
        local offset = floor(ratio * (trackH - thumbH) / px + 0.5) * px
        thumb:SetHeight(thumbH)
        thumb:ClearAllPoints()
        thumb:SetPoint("TOP", track, "TOP", 0, -offset)
        return true
    end

    local function CursorY()
        local _, y = GetCursorPosition()
        local scale = SafeNumber(track:GetEffectiveScale(), 1)
        if scale <= 0 then scale = 1 end
        return SafeNumber(y, 0) / scale
    end

    -- Direct write: cancels easing, snaps, clamps, refreshes the thumb.
    local function WriteDirect(value)
        local ctl = smoothScrollState[scrollFrame]
        if ctl then
            ctl:ScrollTo(value, true, true)
        else
            local range = Range()
            if value > range then value = range end
            if value < 0 then value = 0 end
            scrollFrame:SetVerticalScroll(value)
        end
        bar:Update()
    end

    local function StopDrag()
        if not dragging then return end
        dragging = false
        hit:SetScript("OnUpdate", nil)
        RefreshScrollChildRoundedSurfaces(scrollFrame)
    end

    local function DragTick()
        if not IsMouseButtonDown("LeftButton") then
            StopDrag()
            return
        end
        local range = Range()
        local travel = SafeNumber(track:GetHeight(), 0) - SafeNumber(thumb:GetHeight(), 0)
        if range <= 0 or travel <= 0 then return end
        local dy = dragStartY - CursorY()
        WriteDirect(dragStartScroll + (dy / travel) * range)
    end

    local function StartDrag(fromScroll)
        dragging = true
        dragStartY = CursorY()
        dragStartScroll = fromScroll
        hit:SetScript("OnUpdate", DragTick)
    end

    hit:SetScript("OnMouseDown", function(_, button)
        if button ~= "LeftButton" then return end
        local range = Range()
        if range <= 0 then return end
        local ctl = smoothScrollState[scrollFrame]
        if ctl then ctl:Cancel() end
        local cy = CursorY()
        local thumbTop = SafeNumber(thumb:GetTop(), nil)
        local thumbBottom = SafeNumber(thumb:GetBottom(), nil)
        if thumbTop and thumbBottom and cy <= thumbTop and cy >= thumbBottom then
            StartDrag(ReadScrollOffset(scrollFrame))
            return
        end
        -- Click-to-jump: centre the thumb under the cursor, then keep dragging.
        local trackTop = SafeNumber(track:GetTop(), 0)
        local trackH = SafeNumber(track:GetHeight(), 0)
        local thumbH = SafeNumber(thumb:GetHeight(), 0)
        local travel = trackH - thumbH
        if travel <= 0 then return end
        local frac = (trackTop - cy - thumbH / 2) / travel
        if frac < 0 then frac = 0 elseif frac > 1 then frac = 1 end
        WriteDirect(frac * range)
        StartDrag(ReadScrollOffset(scrollFrame))
    end)
    hit:SetScript("OnMouseUp", function(_, button)
        if button == "LeftButton" then StopDrag() end
    end)
    hit:SetScript("OnHide", StopDrag)

    local function Refresh() bar:Update() end
    scrollFrame:HookScript("OnVerticalScroll", Refresh)
    scrollFrame:HookScript("OnScrollRangeChanged", Refresh)
    scrollFrame:HookScript("OnSizeChanged", Refresh)
    scrollFrame:HookScript("OnShow", Refresh)

    bar:Retint()
    scrollBarRegistry[bar] = true
    EnsureScrollBarAccentHook()
    bar:Update()
    return bar
end

function UIKit.DisablePixelSnap(obj)
    if not obj then return end
    if obj.SetSnapToPixelGrid then obj:SetSnapToPixelGrid(false) end
    if obj.SetTexelSnappingBias then obj:SetTexelSnappingBias(0) end

    if obj.GetStatusBarTexture then
        local ok, tex = pcall(obj.GetStatusBarTexture, obj)
        if ok and tex then
            if tex.SetSnapToPixelGrid then tex:SetSnapToPixelGrid(false) end
            if tex.SetTexelSnappingBias then tex:SetTexelSnappingBias(0) end
        end
    end
end

function UIKit.SetSizePx(frame, widthPixels, heightPixels)
    if not frame then return end
    local core = GetCore()
    if core and core.SetPixelPerfectSize then
        core:SetPixelPerfectSize(frame, widthPixels, heightPixels)
        return
    end
    SetRegionSizePx(frame, widthPixels, heightPixels, frame)
end

function UIKit.SetHeightPx(frame, heightPixels)
    if not frame then return end
    local core = GetCore()
    if core and core.SetPixelPerfectHeight then
        core:SetPixelPerfectHeight(frame, heightPixels)
        return
    end
    SetRegionSizePx(frame, nil, heightPixels, frame)
end

function UIKit.SetPointPx(frame, point, relativeTo, relativePoint, xPixels, yPixels)
    if not frame then return end
    local core = GetCore()
    if core and core.SetPixelPerfectPoint then
        core:SetPixelPerfectPoint(frame, point, relativeTo, relativePoint, xPixels, yPixels)
        return
    end
    frame:SetPoint(point, relativeTo, relativePoint, Pixels(xPixels or 0, frame), Pixels(yPixels or 0, frame))
end

function UIKit.SetInsetPointsPx(frame, anchor, leftPixels, rightPixels, topPixels, bottomPixels)
    if not frame then return end
    anchor = anchor or frame:GetParent()
    if not anchor then return end

    if rightPixels == nil and topPixels == nil and bottomPixels == nil then
        rightPixels = leftPixels or 0
        topPixels = leftPixels or 0
        bottomPixels = leftPixels or 0
    else
        rightPixels = rightPixels or 0
        topPixels = topPixels or 0
        bottomPixels = bottomPixels or 0
    end

    local px = GetPixelSize(frame)
    frame:ClearAllPoints()
    frame:SetPoint("TOPLEFT", anchor, "TOPLEFT", Round(leftPixels or 0) * px, -Round(topPixels) * px)
    frame:SetPoint("BOTTOMRIGHT", anchor, "BOTTOMRIGHT", -Round(rightPixels) * px, Round(bottomPixels) * px)
end

function UIKit.ResolveFontPath(fontName)
    if type(fontName) == "string" and fontName:find("[/\\]") then return fontName end
    if fontName and LSM then
        local path = LSM:Fetch("font", fontName, true)
        if path then return path end
    end
    return Helpers.GetGeneralFont()
end

function UIKit.GetBackdropInfo(borderTextureName, borderSizePixels, frame)
    local edgeFile = nil
    local edgeSize = 0

    if borderTextureName and borderTextureName ~= "None" and LSM then
        edgeFile = LSM:Fetch("border", borderTextureName)
        edgeSize = Pixels(borderSizePixels or 1, frame)
    end

    local px = GetPixelSize(frame)
    return {
        bgFile = "Interface\\Buttons\\WHITE8x8",
        edgeFile = edgeFile,
        tile = false,
        tileSize = 0,
        edgeSize = edgeSize,
        insets = { left = 0, right = px, top = 0, bottom = px },
    }
end

function UIKit.CreateBorderLines(frame)
    if frame._quiRoundedSurface then return frame._quiRoundedSurface.border end
    local state = borderLineState[frame]
    if state and state.edges then return state.edges end

    local borders = BuildEdgeTextures(frame, {}, { layer = "OVERLAY", subLevel = 7 })

    for _, line in pairs(borders) do
        ApplyColorTexture(line, 0, 0, 0, 1)
    end

    borderLineState[frame] = {
        edges = borders,
        sizePixels = 1,
        color = { 0, 0, 0, 1 },
        hidden = false,
    }

    UIKit.RegisterScaleRefresh(frame, "borderLines", RefreshBorderLines)
    RefreshBorderLines(frame)
    UIKit.QueueScaleRefresh(2)
    return borders
end

function UIKit.UpdateBorderLines(frame, sizePixels, r, g, b, a, hide)
    if frame._quiRoundedSurface then
        local rounded = frame._quiRoundedSurface
        local showBorder = not hide and (sizePixels or 1) > 0
        local cr, cg, cb, ca = SafeColorChannel(r, 0), SafeColorChannel(g, 0), SafeColorChannel(b, 0), SafeColorChannel(a, 1)
        if rounded.SetBorderColor then
            rounded:SetBorderColor(cr, cg, cb, ca)
        else
            for _, texture in pairs(rounded.border) do
                texture:SetVertexColor(cr, cg, cb, ca)
            end
        end
        if rounded.borderShown ~= showBorder then
            rounded.borderShown = showBorder
            for _, texture in pairs(rounded.border) do
                texture:SetShown(showBorder)
            end
        end
        return
    end
    local state = borderLineState[frame]
    if not state then
        UIKit.CreateBorderLines(frame)
        state = borderLineState[frame]
    end
    if not state then return end

    local newSize = sizePixels or state.sizePixels or 1
    local newR, newG, newB, newA = SafeColorChannel(r, 0), SafeColorChannel(g, 0), SafeColorChannel(b, 0), SafeColorChannel(a, 1)
    local newHidden = hide or (newSize or 0) <= 0
    local color = state.color
    local hasSecretColor = IsSecretProbe(newR) or IsSecretProbe(newG)
        or IsSecretProbe(newB) or IsSecretProbe(newA)
    local sameSize = state.sizePixels == newSize
    local sameHidden = state.hidden == newHidden
    if not hasSecretColor and not state.hasSecretColor and sameSize and sameHidden and color
        and color[1] == newR
        and color[2] == newG
        and color[3] == newB
        and color[4] == newA then
        return
    end

    state.sizePixels = newSize
    state.hasSecretColor = hasSecretColor
    if not color then
        color = {}
        state.color = color
    end
    color[1], color[2], color[3], color[4] = newR, newG, newB, newA
    state.hidden = newHidden

    if sameSize and sameHidden then
        ApplyBorderLineColor(state.edges, color)
        return
    end

    RefreshBorderLines(frame)
end

function UIKit.CreateText(parent, fontSize, fontPath, fontOutline, layer)
    local text = parent:CreateFontString(nil, layer or "OVERLAY")
    local path = fontPath or UIKit.ResolveFontPath()
    local outline = fontOutline or (Helpers and Helpers.GetGeneralFontOutline and Helpers.GetGeneralFontOutline()) or "OUTLINE"
    local core = GetCore()
    if core and core.ApplyFont then
        core:ApplyFont(text, parent, fontSize, path, outline)
    else
        CJKFont(text, path, fontSize, outline)
    end
    text:SetTextColor(1, 1, 1, 1)
    text:SetWordWrap(false)
    return text
end

function UIKit.CreateRoundedSurface(frame, opts)
    opts = opts or {}
    local surface = frame._quiRoundedSurface
    local isNewSurface = not surface
    if not surface then
        local function isSecret(v)
            local fn = Helpers and Helpers.IsSecretValue
            if fn then return fn(v) end
            return issecretvalue ~= nil and issecretvalue(v) or false
        end
        local function isColorTable(tbl)
            if isSecret(tbl) then return false end -- @secret-policy: reject-secret-value
            if type(tbl) ~= "table" then return false end
            if canaccesstable and not canaccesstable(tbl) then return false end
            return true
        end
        surface = {frame = frame, fill = {}, border = {}, shown = true, borderShown = true, _isColorTable = isColorTable}
        frame._quiRoundedSurface = surface
        local path = Helpers.AssetPath .. "appearance\\RoundedSurfaceStrokes.tga"
        for _, name in ipairs({"center", "left", "right", "tl", "tr", "bl", "br"}) do
            local texture = frame:CreateTexture(nil, opts.layer or "BACKGROUND", nil, opts.subLevel or -7)
            if #name == 2 then texture:SetTexture(path, "CLAMP", "CLAMP", "NEAREST") else texture:SetColorTexture(1, 1, 1, 1) end
            UIKit.DisablePixelSnap(texture)
            surface.fill[name] = texture
        end
        for _, name in ipairs({"top", "bottom", "left", "right", "tl", "tr", "bl", "br"}) do
            local texture = frame:CreateTexture(nil, opts.layer or "BACKGROUND", nil, (opts.subLevel or -7) + 1)
            if #name == 2 then texture:SetTexture(path, "CLAMP", "CLAMP", "NEAREST") else texture:SetColorTexture(1, 1, 1, 1) end
            UIKit.DisablePixelSnap(texture)
            surface.border[name] = texture
        end
        local background = {alpha = 1}
        surface.background = background
        function background:SetAlpha(alpha)
            if isSecret(alpha) then
                self.alpha = nil -- @secret-policy: passthrough-invalidate-cache
            else
                if self.alpha ~= nil and not isSecret(self.alpha) and self.alpha == alpha then return end
                self.alpha = alpha
            end
            for _, texture in pairs(surface.fill) do texture:SetAlpha(alpha) end
        end
        function background:GetAlpha() return self.alpha end
        function background:Show()
            for _, texture in pairs(surface.fill) do texture:Show() end
        end
        function background:Hide()
            for _, texture in pairs(surface.fill) do texture:Hide() end
        end
        function background:IsShown() return surface.fill.center:IsShown() end
        function background:SetVertexColor(r, g, b, a)
            if isSecret(r) or isSecret(g) or isSecret(b) or isSecret(a) then
                self.color = nil -- @secret-policy: passthrough-invalidate-cache
                for _, texture in pairs(surface.fill) do texture:SetVertexColor(r, g, b, a) end
                return
            end
            local alpha = a or 1
            local c = self.color
            if c and c[1] == r and c[2] == g and c[3] == b and c[4] == alpha then return end
            if c then
                c[1], c[2], c[3], c[4] = r, g, b, alpha
            else
                self.color = {r, g, b, alpha}
            end
            for _, texture in pairs(surface.fill) do texture:SetVertexColor(r, g, b, alpha) end
        end
        background.SetColorTexture = background.SetVertexColor
        function background:GetVertexColor()
            if not self.color then return nil end
            return unpack(self.color)
        end
        function surface:SetBorderColor(r, g, b, a)
            if isSecret(r) or isSecret(g) or isSecret(b) or isSecret(a) then
                self.borderColor = nil -- @secret-policy: passthrough-invalidate-cache
                for _, texture in pairs(self.border) do texture:SetVertexColor(r, g, b, a) end
                return
            end
            local alpha = a or 1
            local c = self.borderColor
            if c and c[1] == r and c[2] == g and c[3] == b and c[4] == alpha then return end
            if c then
                c[1], c[2], c[3], c[4] = r, g, b, alpha
            else
                self.borderColor = {r, g, b, alpha}
            end
            for _, texture in pairs(self.border) do texture:SetVertexColor(r, g, b, alpha) end
        end
        function surface:SetColors(border, bg)
            if isColorTable(bg) then
                self.background:SetVertexColor(bg[1], bg[2], bg[3], bg[4])
            end
            if isColorTable(border) then
                self:SetBorderColor(border[1], border[2], border[3], border[4])
            end
        end
        function surface:Hide()
            self.shown = false
            self.borderShown = false
            for _, texture in pairs(self.fill) do texture:Hide() end
            for _, texture in pairs(self.border) do texture:Hide() end
        end
        function surface:Show()
            self.shown = true
            self.borderShown = true
            for _, texture in pairs(self.fill) do texture:Show() end
            for _, texture in pairs(self.border) do texture:Show() end
            self:Refresh()
        end
        local abs = math.abs
        local offsets = { left = 0, right = 0, top = 0, bottom = 0 }
        local function UpdateCorner(texture, point, tile, flipX, flipY, ox, oy, geometryChanged, texChanged, cornerSizeChanged, pointChanged)
            if geometryChanged then
                texture:ClearAllPoints()
            end
            if cornerSizeChanged then
                texture:SetSize(surface.cornerSize, surface.cornerSize)
            end
            if texChanged then
                local radius = surface.resolvedRadius
                local l = (tile % 64) / 64
                local right = l + radius / 2048
                local topUV = floor(tile / 64) / 4
                local bottomUV = topUV + radius / 128
                texture:SetTexCoord(flipX and right or l, flipX and l or right, flipY and bottomUV or topUV, flipY and topUV or bottomUV)
            end
            if pointChanged then
                texture:SetPoint(point, frame, point, ox, oy)
            end
        end
        local function UpdateRect(texture, first, x1, y1, firstChanged, second, x2, y2, secondChanged, geometryChanged)
            if geometryChanged then texture:ClearAllPoints() end
            if firstChanged then texture:SetPoint(first, frame, first, x1, y1) end
            if secondChanged then texture:SetPoint(second, frame, second, x2, y2) end
        end
        local function GetPosition()
            if frame.IsAnchoringRestricted then
                local restricted = frame:IsAnchoringRestricted()
                if Helpers.IsSecretValue(restricted) or restricted then return end
            end
            local left = frame.GetLeft and frame:GetLeft()
            local bottom = frame.GetBottom and frame:GetBottom()
            if Helpers.IsSecretValue(left) or Helpers.IsSecretValue(bottom) then return end
            return left, bottom
        end
        function surface:Refresh()
            local owner = self.frame
            local px = GetPixelSize(owner)
            local stroke = math.min(8, math.max(1, Round(self.borderPixels)))
            local radius = math.min(16, math.max(stroke, Round(self.radius)))
            local width, height = owner:GetWidth(), owner:GetHeight()
            if Helpers.IsSecretValue(width) then width = nil end
            if Helpers.IsSecretValue(height) then height = nil end
            if width and width > 0 then radius = math.min(radius, math.max(1, floor(width / (2 * px)))) end
            if height and height > 0 then radius = math.min(radius, math.max(1, floor(height / (2 * px)))) end
            stroke = math.min(stroke, radius)
            local edge = stroke * px
            local r = radius * px
            local left, bottom = GetPosition()
            self.left, self.bottom = left, bottom
            local dl, dr, dt, db = 0, 0, 0, 0
            if type(left) == "number" and type(bottom) == "number" and width and height then
                dl = Round(left / px) * px - left
                dr = Round((left + width) / px) * px - left - width
                db = Round(bottom / px) * px - bottom
                dt = Round((bottom + height) / px) * px - bottom - height
            end
            local fillTexChanged = self.resolvedRadius ~= radius
            local borderTexChanged = fillTexChanged or self.stroke ~= stroke
            local cornerSizeChanged = self.cornerSize ~= r
            local edgeSizeChanged = self.edgeSize ~= edge
            local geometryChanged = self.pixelSize ~= px or self.width ~= width or self.height ~= height
                or borderTexChanged
            local leftChanged = geometryChanged or abs(offsets.left - dl) >= 1e-7
            local rightChanged = geometryChanged or abs(offsets.right - dr) >= 1e-7
            local topChanged = geometryChanged or abs(offsets.top - dt) >= 1e-7
            local bottomChanged = geometryChanged or abs(offsets.bottom - db) >= 1e-7
            if not (leftChanged or rightChanged or topChanged or bottomChanged) then return end
            offsets.left, offsets.right, offsets.top, offsets.bottom = dl, dr, dt, db
            self.pixelSize, self.width, self.height = px, width, height
            self.resolvedRadius, self.stroke, self.cornerSize, self.edgeSize = radius, stroke, r, edge

            local tlChanged = leftChanged or topChanged
            local trChanged = rightChanged or topChanged
            local blChanged = leftChanged or bottomChanged
            local brChanged = rightChanged or bottomChanged
            local fillTile = radius - 1
            local borderTile = fillTile + stroke * 16

            UpdateCorner(self.fill.tl, "TOPLEFT", fillTile, false, false, dl, dt, geometryChanged, fillTexChanged, cornerSizeChanged, tlChanged)
            UpdateCorner(self.border.tl, "TOPLEFT", borderTile, false, false, dl, dt, geometryChanged, borderTexChanged, cornerSizeChanged, tlChanged)
            UpdateCorner(self.fill.tr, "TOPRIGHT", fillTile, true, false, dr, dt, geometryChanged, fillTexChanged, cornerSizeChanged, trChanged)
            UpdateCorner(self.border.tr, "TOPRIGHT", borderTile, true, false, dr, dt, geometryChanged, borderTexChanged, cornerSizeChanged, trChanged)
            UpdateCorner(self.fill.bl, "BOTTOMLEFT", fillTile, false, true, dl, db, geometryChanged, fillTexChanged, cornerSizeChanged, blChanged)
            UpdateCorner(self.border.bl, "BOTTOMLEFT", borderTile, false, true, dl, db, geometryChanged, borderTexChanged, cornerSizeChanged, blChanged)
            UpdateCorner(self.fill.br, "BOTTOMRIGHT", fillTile, true, true, dr, db, geometryChanged, fillTexChanged, cornerSizeChanged, brChanged)
            UpdateCorner(self.border.br, "BOTTOMRIGHT", borderTile, true, true, dr, db, geometryChanged, borderTexChanged, cornerSizeChanged, brChanged)

            UpdateRect(self.fill.center, "TOPLEFT", r + dl, dt, tlChanged, "BOTTOMRIGHT", -r + dr, db, brChanged, geometryChanged)
            UpdateRect(self.fill.left, "TOPLEFT", dl, -r + dt, tlChanged, "BOTTOMLEFT", dl, r + db, blChanged, geometryChanged)
            UpdateRect(self.fill.right, "TOPRIGHT", dr, -r + dt, trChanged, "BOTTOMRIGHT", dr, r + db, brChanged, geometryChanged)
            UpdateRect(self.border.top, "TOPLEFT", r + dl, dt, tlChanged, "TOPRIGHT", -r + dr, dt, trChanged, geometryChanged)
            UpdateRect(self.border.bottom, "BOTTOMLEFT", r + dl, db, blChanged, "BOTTOMRIGHT", -r + dr, db, brChanged, geometryChanged)
            UpdateRect(self.border.left, "TOPLEFT", dl, -r + dt, tlChanged, "BOTTOMLEFT", dl, r + db, blChanged, geometryChanged)
            UpdateRect(self.border.right, "TOPRIGHT", dr, -r + dt, trChanged, "BOTTOMRIGHT", dr, r + db, brChanged, geometryChanged)

            if cornerSizeChanged then
                self.fill.left:SetWidth(r)
                self.fill.right:SetWidth(r)
            end
            if edgeSizeChanged then
                self.border.top:SetHeight(edge)
                self.border.bottom:SetHeight(edge)
                self.border.left:SetWidth(edge)
                self.border.right:SetWidth(edge)
            end
        end
        function surface:EnablePositionTracking()
            self._trackingPosition = true
            if self._positionHookInstalled or not frame.HookScript then return end
            self._positionHookInstalled = true
            frame:HookScript("OnUpdate", function()
                if not surface._trackingPosition or not surface.shown then return end
                local left, bottom = GetPosition()
                if left ~= surface.left or bottom ~= surface.bottom then surface:Refresh() end
            end)
        end
        if frame.HookScript then
            frame:HookScript("OnSizeChanged", function() surface:Refresh() end)
            frame:HookScript("OnShow", function() surface:Refresh() end)
        end
        UIKit.RegisterScaleRefresh(frame, "roundedSurface", function() surface:Refresh() end)
    end
    if opts.trackPosition == true and surface.EnablePositionTracking then
        surface:EnablePositionTracking()
    elseif opts.trackPosition == false then
        surface._trackingPosition = false
    end
    surface.radius = opts.radius or surface.radius or 8
    surface.borderPixels = opts.borderPixels or surface.borderPixels or 1
    local isColorTable = surface._isColorTable
    local borderColor = opts.borderColor
    if isColorTable(borderColor) then
        surface:SetBorderColor(borderColor[1], borderColor[2], borderColor[3], borderColor[4])
    else
        surface:SetBorderColor(0.3, 0.36, 0.39, 0.5)
    end
    local bgColor = opts.bgColor
    if isColorTable(bgColor) then
        surface.background:SetVertexColor(bgColor[1], bgColor[2], bgColor[3], bgColor[4])
    else
        surface.background:SetVertexColor(0.12, 0.15, 0.18, 1)
    end
    surface:Refresh()
    if isNewSurface and surface.left == nil and surface.bottom == nil and _G.C_Timer and _G.C_Timer.After and UIKit.ScheduleRefreshRoundedSurfaces then
        UIKit.ScheduleRefreshRoundedSurfaces(frame)
    end
    return surface
end

function UIKit.CreateBackground(parent, r, g, b, a)
    local bg = parent:CreateTexture(nil, "BACKGROUND")
    bg:SetAllPoints()
    bg:SetTexture("Interface\\Buttons\\WHITE8x8")
    bg:SetVertexColor(r or 0.149, g or 0.149, b or 0.149, a or 1)
    UIKit.DisablePixelSnap(bg)
    return bg
end

function UIKit.CreateBackdropBorder(parent, borderSizePixels, r, g, b, a)
    local border = parent.Border
    if not border or not backdropBorderState[border] then
        border = CreateFrame("Frame", nil, parent)
        border:SetFrameStrata(parent:GetFrameStrata())
        border:SetFrameLevel(parent:GetFrameLevel() + 1)
        UIKit.CreateBorderLines(border)
        backdropBorderState[border] = { parent = parent }
        UIKit.RegisterScaleRefresh(border, "backdropBorder", ApplyBackdropBorderLayout)

        function border:SetBackdrop(backdrop)
            local state = backdropBorderState[self]
            if not state then return end
            if not backdrop then
                state.hidden = true
                ApplyBackdropBorderState(self)
                return
            end

            local edgeSize = backdrop.edgeSize or 0
            local pixelSize = GetPixelSize(self)
            local sizePixels = edgeSize > 0 and max(0, Round(edgeSize / pixelSize)) or 0
            state.sizePixels = sizePixels
            state.hidden = sizePixels <= 0
            ApplyBackdropBorderState(self)
        end

        function border:SetBackdropBorderColor(br, bg_, bb, ba)
            local state = backdropBorderState[self]
            if not state then return end
            state.color = { br or 0, bg_ or 0, bb or 0, ba or 1 }
            ApplyBackdropBorderState(self)
        end

        function border:SetBackdropColor()
        end
    end

    local state = backdropBorderState[border]
    state.parent = parent
    state.sizePixels = borderSizePixels or 1
    state.color = { r or 0, g or 0, b or 0, a or 1 }
    state.hidden = (borderSizePixels or 0) <= 0

    parent.Border = border
    ApplyBackdropBorderLayout(border)
    return border
end

function UIKit.CreateAccentCheckbox(parent, options)
    options = options or {}
    local size = options.size or 25
    local checked = options.checked and true or false
    local onChange = options.onChange

    local colors = options.colors
    if not colors and QUI and QUI.GUI and QUI.GUI.Colors then
        colors = QUI.GUI.Colors
    end
    colors = colors or DEFAULT_CHECKBOX_COLORS

    local accent = colors.accent or {0.204, 0.827, 0.6, 1}
    local accentHover = colors.accentHover or accent
    local bgDark = colors.bg or {0.051, 0.067, 0.09, 1}

    local checkbox = CreateFrame("Button", nil, parent)
    accentCheckboxState[checkbox] = { sizePixels = size }
    UIKit.SetSizePx(checkbox, size, size)
    -- Disabled keeps its hit target (reason tooltip); clicks are swallowed
    -- by the engine's disabled state, never by EnableMouse(false).
    if checkbox.SetMotionScriptsWhileDisabled then checkbox:SetMotionScriptsWhileDisabled(true) end

    checkbox.bg = UIKit.CreateBackground(checkbox)
    UIKit.CreateBorderLines(checkbox)

    local mark = checkbox:CreateTexture(nil, "OVERLAY")
    mark:SetTexture("Interface\\Buttons\\UI-CheckBox-Check")
    mark:SetDesaturated(true)
    mark:SetVertexColor(bgDark[1], bgDark[2], bgDark[3], 1)
    mark:Hide()
    checkbox.mark = mark

    local hovered = false
    local enabled = true
    local disabledReason = nil
    local function UpdateVisual()
        -- Disabled mutes the CONTROL only (.30); the owning row handles its
        -- label / description separately, never the whole row's alpha.
        if checkbox.SetAlpha then checkbox:SetAlpha(enabled and 1 or 0.3) end
        if checked then
            checkbox.bg:SetVertexColor(accent[1], accent[2], accent[3], 1)
            if hovered then
                UIKit.UpdateBorderLines(checkbox, 1, accentHover[1], accentHover[2], accentHover[3], 1)
            else
                UIKit.UpdateBorderLines(checkbox, 1, accent[1], accent[2], accent[3], 1)
            end
            checkbox.mark:Show()
        else
            checkbox.bg:SetVertexColor(1, 1, 1, 0.06)
            if hovered then
                UIKit.UpdateBorderLines(checkbox, 1, accent[1], accent[2], accent[3], 1)
            else
                UIKit.UpdateBorderLines(checkbox, 1, 1, 1, 1, 0.2)
            end
            checkbox.mark:Hide()
        end
    end

    checkbox._RefreshVisual = UpdateVisual
    UIKit.RegisterScaleRefresh(checkbox, "accentCheckbox", function(owner)
        RefreshAccentCheckboxLayout(owner)
        if owner._RefreshVisual then owner:_RefreshVisual() end
    end)
    RefreshAccentCheckboxLayout(checkbox)

    function checkbox:GetChecked()
        return checked
    end

    function checkbox:SetChecked(val, skipOnChange)
        checked = val and true or false
        UpdateVisual()
        if not skipOnChange and onChange then
            onChange(checked)
        end
    end

    function checkbox:Toggle(skipOnChange)
        self:SetChecked(not checked, skipOnChange)
    end

    function checkbox:SetHovered(val)
        hovered = val and true or false
        UpdateVisual()
    end

    local nativeEnable, nativeDisable = checkbox.Enable, checkbox.Disable
    function checkbox:SetEnabled(val, reason)
        enabled = val and true or false
        disabledReason = (not enabled) and reason or nil
        if enabled then
            if nativeEnable then nativeEnable(self) end
        else
            if nativeDisable then nativeDisable(self) end
        end
        UpdateVisual()
    end

    function checkbox:GetDisabledReason()
        if enabled then return nil end
        local reason = disabledReason
        if type(reason) == "function" then reason = reason(self) end
        if type(reason) == "string" and reason ~= "" then return reason end
        return nil
    end

    checkbox:SetScript("OnClick", function(self)
        if not enabled then return end
        self:Toggle()
    end)
    checkbox:SetScript("OnEnter", function(self)
        self:SetHovered(true)
    end)
    checkbox:SetScript("OnLeave", function(self)
        self:SetHovered(false)
    end)
    -- Native Enable()/Disable() re-sync the state model.
    checkbox:HookScript("OnEnable", function()
        enabled = true
        UpdateVisual()
    end)
    checkbox:HookScript("OnDisable", function()
        enabled = false
        UpdateVisual()
    end)
    local reasonShown = false
    checkbox:HookScript("OnEnter", function(self)
        if enabled then return end
        local reason = self:GetDisabledReason()
        if reason then
            reasonShown = UIKit.ShowTooltipOption(self, reason, options) and true or false
        end
    end)
    checkbox:HookScript("OnLeave", function(self)
        if reasonShown then
            reasonShown = false
            UIKit.HideTooltipOption(self)
        end
    end)

    checkbox:SetChecked(checked, true)
    return checkbox
end

function UIKit.CreateChevronCaret(parent, options)
    options = options or {}

    local caret = CreateFrame("Frame", nil, parent)
    caret.line1 = caret:CreateTexture(nil, options.layer or "OVERLAY")
    caret.line2 = caret:CreateTexture(nil, options.layer or "OVERLAY")

    chevronCaretState[caret] = {
        parent = parent,
        point = options.point or "RIGHT",
        relativeTo = options.relativeTo or parent,
        relativePoint = options.relativePoint or options.point or "RIGHT",
        xPixels = options.xPixels or 0,
        yPixels = options.yPixels or 0,
        sizePixels = options.sizePixels or 10,
        lineWidthPixels = options.lineWidthPixels or 6,
        lineHeightPixels = options.lineHeightPixels or 1,
        expanded = options.expanded and true or false,
        collapsedDirection = options.collapsedDirection or "left",
        color = {
            options.r or 1,
            options.g or 1,
            options.b or 1,
            options.a or 1,
        },
    }

    UIKit.RegisterScaleRefresh(caret, "chevronCaret", function(owner)
        RefreshChevronCaretLayout(owner)
    end)
    RefreshChevronCaretLayout(caret)
    return caret
end

function UIKit.SetChevronCaretExpanded(caret, expanded)
    local state = chevronCaretState[caret]
    if not state then return end
    state.expanded = expanded and true or false
    RefreshChevronCaretLayout(caret)
end

function UIKit.SetChevronCaretColor(caret, r, g, b, a)
    local state = chevronCaretState[caret]
    if not state then return end
    state.color = { r or 1, g or 1, b or 1, a or 1 }
    RefreshChevronCaretLayout(caret)
end

function UIKit.CreateIcon(parent, size, borderSizePixels, r, g, b, a)
    local iconFrame = CreateFrame("Frame", nil, parent)
    UIKit.SetSizePx(iconFrame, size, size)
    iconFrame:SetPoint("TOPLEFT", parent, "TOPLEFT", 0, 0)

    local border = iconFrame:CreateTexture(nil, "BACKGROUND", nil, -8)
    border:SetAllPoints(iconFrame)
    ApplyColorTexture(border, r or 0, g or 0, b or 0, a or 1)
    iconFrame.border = border

    local iconTexture = iconFrame:CreateTexture(nil, "ARTWORK")
    UIKit.SetInsetPointsPx(iconTexture, iconFrame, borderSizePixels or 1)
    iconTexture:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    local core = GetCore()
    if core and core.ApplyPixelSnapping then
        core:ApplyPixelSnapping(iconTexture)
    end
    iconFrame.texture = iconTexture

    iconState[iconFrame] = {
        sizePixels = size,
        borderSizePixels = borderSizePixels or 1,
        color = { r or 0, g or 0, b or 0, a or 1 },
        texture = iconTexture,
        borderTexture = border,
    }
    UIKit.RegisterScaleRefresh(iconFrame, "iconLayout", RefreshIconLayout)

    parent.icon = iconFrame
    parent.iconTexture = iconTexture
    parent.iconBorder = border
    return iconFrame
end

local BUTTON_FALLBACK_COLORS = {
    accent = { 0.204, 0.827, 0.6, 1 },
    text = { 1, 1, 1, 1 },
    textDim = { 1, 1, 1, 0.6 },
}

-- CreateButton state palette: GUI.Colors tokens when the theme is loaded,
-- literal ladder otherwise (headless / theme-less callers).
local BUTTON_STATE_FALLBACK = {
    disabled = { 1, 1, 1, 0.30 },
    disabledBg = { 1, 1, 1, 0.04 },
}
local BUTTON_DESTRUCTIVE_RGB = { 0.85, 0.30, 0.30, 1 }
local function ButtonToken(key, fallback)
    local C = _G.QUI and _G.QUI.GUI and _G.QUI.GUI.Colors
    local c = C and C[key]
    if type(c) == "table" and c[1] then return c end
    return fallback
end

-- Live CreateButton instances (weak): one accent listener re-tints every
-- primary / selected button instead of one listener per button (the options
-- panel rebuilds its buttons on every refresh).
local buttonStateRegistry = (Helpers and Helpers.CreateStateTable and Helpers.CreateStateTable()) or setmetatable({}, { __mode = "k" })
local buttonAccentHooked = false
local function EnsureButtonAccentHook()
    if buttonAccentHooked then return end
    local gui = _G.QUI and _G.QUI.GUI
    if not (gui and gui.OnAccentChanged) then return end
    buttonAccentHooked = true
    gui:OnAccentChanged(function()
        for button in pairs(buttonStateRegistry) do
            if button.RefreshVisualState then button.RefreshVisualState() end
        end
    end)
end

-- Tooltip option shared by CreateButton / CreateCloseButton / CreateIconButton.
-- `opts.tooltip` is a string, a { title = , text = } table, or a function
-- `fn(tip, frame)` that returns a string and/or calls tip:AddLine/SetText.
-- The options-owned fade service (QUI.GUI.Tooltip; QUI_Options is LoD so it
-- may not exist yet) is used when the frame lives under the options panel or
-- opts.serviceTooltip is set; otherwise GameTooltip (the function then
-- receives GameTooltip as `tip`). opts.nativeTooltip forces GameTooltip.
-- opts.legacyTooltipFn keeps the CreateIconButton contract `fn(frame)` that
-- writes GameTooltip itself.
local function ResolveTooltipService(frame, opts)
    if opts.nativeTooltip then return nil end
    local gui = QUI and QUI.GUI
    local svc = gui and gui.Tooltip
    if not svc or type(svc.Show) ~= "function" then return nil end
    if opts.serviceTooltip then return svc end
    if svc.IsPanelAnchor and svc:IsPanelAnchor(frame) then return svc end
    return nil
end

function UIKit.ShowTooltipOption(frame, tooltip, opts)
    opts = opts or {}
    if tooltip == nil or not frame then return false end
    local legacyFn = type(tooltip) == "function" and opts.legacyTooltipFn
    local svc = (not legacyFn) and ResolveTooltipService(frame, opts) or nil
    if svc then
        local title, body = opts.tooltipTitle, tooltip
        if type(tooltip) == "table" then
            title, body = tooltip.title or title, tooltip.text
        end
        return svc:Show(frame, body, { title = title, anchor = opts.tooltipAnchor })
    end
    if not GameTooltip then return false end
    GameTooltip:SetOwner(frame, opts.tooltipAnchor or "ANCHOR_RIGHT")
    if legacyFn then
        tooltip(frame)
    elseif type(tooltip) == "function" then
        local text = tooltip(GameTooltip, frame)
        if type(text) == "string" and text ~= "" then GameTooltip:AddLine(text, 1, 1, 1, true) end
    elseif type(tooltip) == "table" then
        if tooltip.title then
            local ar, ag, ab = UIKit.GetAccentColor()
            GameTooltip:SetText(tooltip.title, ar, ag, ab, 1)
            if tooltip.text then GameTooltip:AddLine(tooltip.text, 1, 1, 1, true) end
        elseif tooltip.text then
            GameTooltip:SetText(tooltip.text, 1, 1, 1, 1, true)
        end
    else
        GameTooltip:SetText(tostring(tooltip), 1, 1, 1, 1, true)
    end
    GameTooltip:Show()
    return true
end

function UIKit.HideTooltipOption(frame)
    local gui = QUI and QUI.GUI
    local svc = gui and gui.Tooltip
    if svc and type(svc.IsOwned) == "function" and svc:IsOwned(frame) then
        svc:Hide(false, frame)
        return
    end
    if GameTooltip and (not GameTooltip.IsOwned or GameTooltip:IsOwned(frame)) then
        GameTooltip:Hide()
    end
end

function UIKit.AttachTooltipOption(frame, opts)
    if not frame or not opts or opts.tooltip == nil then return end
    if type(frame.HookScript) ~= "function" then return end
    frame:HookScript("OnEnter", function(self)
        UIKit.ShowTooltipOption(self, opts.tooltip, opts)
    end)
    frame:HookScript("OnLeave", function(self)
        UIKit.HideTooltipOption(self)
    end)
end

function UIKit.CreateButton(parent, opts)
    opts = opts or {}
    local gui = QUI and QUI.GUI
    local C = (gui and gui.Colors) or BUTTON_FALLBACK_COLORS
    local override = opts.colors
    local textColor = (override and override.text) or C.text or BUTTON_FALLBACK_COLORS.text
    local function accentRGB()
        local a = override and override.accent
        if type(a) == "function" then
            local r, g, b = a()
            if type(r) == "table" then return r[1], r[2], r[3] end
            return r, g, b
        elseif type(a) == "table" then
            return a[1], a[2], a[3]
        end
        return UIKit.GetAccentColor()
    end
    local button = CreateFrame("Button", nil, parent)
    button:SetSize(opts.width or 120, opts.height or 22)
    -- Disabled keeps its hit target: OnEnter/OnLeave still fire (reason
    -- tooltip) while the engine swallows OnClick.
    if button.SetMotionScriptsWhileDisabled then button:SetMotionScriptsWhileDisabled(true) end

    local rounded = opts.radius and UIKit.CreateRoundedSurface(button, { radius = opts.radius })
    if rounded then
        UIKit.ScheduleRefreshRoundedSurfaces(button)
    end
    local hoverBg
    if rounded then
        hoverBg = rounded.background
    else
        UIKit.CreateBorderLines(button)
        hoverBg = button:CreateTexture(nil, "BACKGROUND")
        hoverBg:SetAllPoints(button)
        hoverBg:SetColorTexture(1, 1, 1, 0.06)
        hoverBg:Hide()
    end
    button._hoverBg = hoverBg

    local btnText = button:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    btnText:SetPoint("CENTER", 0, 0)
    btnText:SetText(opts.text or "Button")
    button.text = btnText

    -- Visual state model: scripts only mutate `state`, RefreshVisualState is
    -- the single place that maps state -> border / fill / text. Palette:
    -- white text by alpha (idle .85, hover/pressed/selected 1, disabled
    -- `disabled` .30); ghost fill white .06 hover (+.04 pressed); primary
    -- accent border + accent fill; destructive same shape in red; selected
    -- `selectedWash` fill + accent border; disabled `disabledBg` fill and
    -- border alpha halved.
    local state = {
        enabled = true,
        hovered = false,
        pressed = false,
        selected = false,
        variant = opts.variant or "ghost",
        reason = nil,
        borderOverride = nil,
    }
    button.state = state

    local function VariantRGB(variantName)
        if variantName == "destructive" then
            local d = ButtonToken("destructive", BUTTON_DESTRUCTIVE_RGB)
            return d[1], d[2], d[3]
        end
        return accentRGB()
    end

    local function RefreshVisualState()
        local s = state
        local variant = s.variant
        local border, fill, text
        if not s.enabled then
            text = ButtonToken("disabled", BUTTON_STATE_FALLBACK.disabled)
            fill = ButtonToken("disabledBg", BUTTON_STATE_FALLBACK.disabledBg)
            if variant == "primary" or variant == "destructive" then
                local r, g, b = VariantRGB(variant)
                border = { r, g, b, 0.25 }
            elseif s.borderOverride then
                local o = s.borderOverride
                border = { o[1], o[2], o[3], (o[4] or 1) * 0.5 }
            else
                border = { 1, 1, 1, 0.10 }
            end
        elseif variant == "primary" or variant == "destructive" then
            local r, g, b = VariantRGB(variant)
            border = { r, g, b, (s.hovered or s.selected) and 1 or 0.5 }
            local fa = s.hovered and 0.20 or 0.12
            if s.pressed then fa = fa + 0.04 end
            fill = { r, g, b, fa }
            text = { textColor[1], textColor[2], textColor[3], 1 }
        elseif s.selected then
            local ar, ag, ab = accentRGB()
            local wash = ButtonToken("selectedWash", nil)
            fill = { ar, ag, ab, (wash and wash[4]) or 0.10 }
            if s.pressed then fill[4] = fill[4] + 0.04 end
            border = { ar, ag, ab, s.hovered and 1 or 0.8 }
            text = { textColor[1], textColor[2], textColor[3], 1 }
        else
            text = { textColor[1], textColor[2], textColor[3], s.hovered and 1 or 0.85 }
            local fa = s.hovered and 0.06 or 0
            if s.pressed then fa = fa + 0.04 end
            fill = { 1, 1, 1, fa }
            border = s.borderOverride or { 1, 1, 1, s.hovered and 0.35 or 0.2 }
        end

        if rounded then
            hoverBg:Show()
            rounded:SetColors(border, fill)
        else
            UIKit.UpdateBorderLines(button, 1, border[1], border[2], border[3], border[4] or 1, false)
            hoverBg:SetAlpha(1)
            if (fill[4] or 0) > 0 then
                hoverBg:SetColorTexture(fill[1], fill[2], fill[3], fill[4])
                hoverBg:Show()
            else
                hoverBg:Hide()
            end
        end
        btnText:SetTextColor(text[1], text[2], text[3], text[4] or 1)
        btnText:SetPoint("CENTER", 0, (s.enabled and s.pressed) and -1 or 0)
    end
    button.RefreshVisualState = RefreshVisualState
    buttonStateRegistry[button] = true
    EnsureButtonAccentHook()

    local f, _, flags = button.text:GetFont()
    local fontPath = opts.font or f
    if not fontPath then
        fontPath = (UIKit.ResolveFontPath and gui and gui.GetFontPath and UIKit.ResolveFontPath(gui:GetFontPath()))
            or (gui and gui.GetFontPath and gui:GetFontPath())
            or DEFAULT_FONT
    end
    CJKFont(button.text, fontPath, opts.fontSize or 10, flags or "")
    button:SetHeight(opts.height or 22)
    if not opts.width or opts.width <= 0 then
        button:SetWidth((button.text:GetStringWidth() or 0) + 24)
    end

    button:SetScript("OnEnter", function()
        state.hovered = true
        RefreshVisualState()
    end)
    button:SetScript("OnLeave", function()
        state.hovered = false
        state.pressed = false
        RefreshVisualState()
    end)
    button:SetScript("OnMouseDown", function()
        if state.enabled then state.pressed = true end
        RefreshVisualState()
    end)
    button:SetScript("OnMouseUp", function()
        state.pressed = false
        RefreshVisualState()
    end)
    -- Native Enable()/Disable() (and anything else that flips the engine
    -- state) re-syncs through the engine scripts.
    button:HookScript("OnEnable", function()
        state.enabled = true
        RefreshVisualState()
    end)
    button:HookScript("OnDisable", function()
        state.enabled = false
        RefreshVisualState()
    end)
    button:HookScript("OnShow", RefreshVisualState)
    UIKit.AttachTooltipOption(button, opts)

    -- Disabled reason: shown on hover through the same tooltip routing as
    -- opts.tooltip (GUI.Tooltip under the options panel, else GameTooltip).
    -- Hooked after AttachTooltipOption so the reason wins while disabled.
    local reasonShown = false
    button:HookScript("OnEnter", function(self)
        if state.enabled then return end
        local reason = self:GetDisabledReason()
        if reason then
            reasonShown = UIKit.ShowTooltipOption(self, reason, opts) and true or false
        end
    end)
    button:HookScript("OnLeave", function(self)
        if reasonShown then
            reasonShown = false
            UIKit.HideTooltipOption(self)
        end
    end)

    if opts.onClick then
        button:SetScript("OnClick", opts.onClick)
    end

    function button:SetText(newText)
        btnText:SetText(newText)
    end

    -- Ghost-only custom border (e.g. a danger tint); survives state refreshes
    -- and is halved with the rest of the border when disabled.
    function button:SetBorderColor(r, g, b, a)
        state.borderOverride = { r or 1, g or 1, b or 1, a or 1 }
        RefreshVisualState()
    end

    button.SetFieldBorderColor = button.SetBorderColor

    local nativeEnable, nativeDisable = button.Enable, button.Disable
    function button:SetEnabled(enabled, reason)
        enabled = enabled and true or false
        state.reason = (not enabled) and reason or nil
        state.enabled = enabled
        if enabled then
            if nativeEnable then nativeEnable(self) end
        else
            if nativeDisable then nativeDisable(self) end
        end
        RefreshVisualState()
    end

    function button:GetDisabledReason()
        if state.enabled then return nil end
        local reason = state.reason
        if type(reason) == "function" then reason = reason(self) end
        if type(reason) == "string" and reason ~= "" then return reason end
        return nil
    end

    function button:SetSelected(selected)
        state.selected = selected and true or false
        RefreshVisualState()
    end

    function button:IsSelected()
        return state.selected
    end

    function button:SetVariant(name)
        state.variant = name or "ghost"
        RefreshVisualState()
    end

    function button:GetVariant()
        return state.variant
    end

    RefreshVisualState()

    return button
end

function UIKit.GetAccentColor()
    local gui = QUI and QUI.GUI
    local core = Helpers.GetCore and Helpers.GetCore()
    local general = core and core.db and core.db.profile and core.db.profile.general
    if gui and gui.ResolveThemePreset and general and general.themePreset then
        return gui:ResolveThemePreset(general.themePreset)
    end
    local custom = general and general.addonAccentColor
    if custom and custom[1] then return custom[1], custom[2], custom[3] end
    local accent = (gui and gui.Colors and gui.Colors.accent) or BUTTON_FALLBACK_COLORS.accent
    return accent[1], accent[2], accent[3]
end

function UIKit.CreateCloseButton(parent, opts)
    opts = opts or {}
    local size = opts.size or 22

    local close = CreateFrame("Button", nil, parent)
    close:SetSize(size, size)
    if opts.point then
        close:SetPoint(opts.point, opts.relativeTo or parent, opts.relativePoint or opts.point, opts.x or 0, opts.y or 0)
    end

    if opts.onClick then close:SetScript("OnClick", opts.onClick) end
    UIKit.SkinCloseButton(close, opts)
    UIKit.AttachTooltipOption(close, opts)

    return close
end

function UIKit.CreateIconButton(parent, opts)
    opts = opts or {}
    local clickButton = opts.clickButton or opts.combatClickButton
    local btn = CreateFrame("Button", opts.name, parent, clickButton and "SecureActionButtonTemplate")
    btn:SetSize(opts.size or 18, opts.size or 18)
    btn:RegisterForClicks(opts.registerClicks or "LeftButtonUp")
    if clickButton then
        btn:SetAttribute("type", "click")
        btn:SetAttribute("clickbutton", clickButton)
        btn:SetAttribute("useOnKeyDown", false)
    end
    if opts.combatClickButton and not opts.clickButton then
        SecureHandlerWrapScript(btn, "OnClick", btn, [[
            if not SecureCmdOptionParse("[combat] true") then return false end
        ]])
    end

    local idle = opts.idleAlpha or 0.85
    local brighten = false

    if opts.atlasTriplet then
        btn:SetNormalAtlas(opts.atlasTriplet .. "-Up")
        btn:SetPushedAtlas(opts.atlasTriplet .. "-Down")
        btn:SetHighlightAtlas(opts.atlasTriplet .. "-Mouseover")
    elseif opts.portrait then
        local icon = btn:CreateTexture(nil, "ARTWORK")
        icon:SetAllPoints()
        SetPortraitTexture(icon, "player")
        btn.icon = icon
        if opts.squareHighlight then btn:SetHighlightTexture("Interface\\Buttons\\ButtonHilight-Square", "ADD") end
    elseif opts.atlas or opts.icon then
        local icon = btn:CreateTexture(nil, "ARTWORK")
        icon:SetAllPoints()
        if opts.atlas then icon:SetAtlas(opts.atlas) else icon:SetTexture(opts.icon) end
        btn.icon = icon
        if opts.squareHighlight then
            btn:SetHighlightTexture("Interface\\Buttons\\ButtonHilight-Square", "ADD")
        else
            icon:SetVertexColor(idle, idle, idle, 1)
            brighten = true
        end
    end

    -- Function tips keep the legacy `fn(self)` contract (they write GameTooltip
    -- themselves); string/table tips ride the options tooltip service when the
    -- button lives under the options panel (see UIKit.ShowTooltipOption).
    local tooltipOpts = opts
    if type(opts.tooltip) == "function" and opts.legacyTooltipFn == nil then
        tooltipOpts = setmetatable({ legacyTooltipFn = true }, { __index = opts })
    end
    local function showTooltip(self)
        if opts.tooltip == nil then return end
        UIKit.ShowTooltipOption(self, opts.tooltip, tooltipOpts)
    end

    btn:SetScript("OnEnter", function(self)
        if brighten and self.icon then self.icon:SetVertexColor(1, 1, 1, 1) end
        showTooltip(self)
        if opts.onEnter then opts.onEnter(self) end
    end)
    btn:SetScript("OnLeave", function(self)
        if brighten and self.icon then self.icon:SetVertexColor(idle, idle, idle, 1) end
        if opts.tooltip ~= nil then UIKit.HideTooltipOption(self) end
        if opts.onLeave then opts.onLeave(self) end
    end)
    if brighten then
        btn:SetScript("OnMouseDown", function(self) self.icon:SetVertexColor(0.72, 0.72, 0.72, 1) end)
        btn:SetScript("OnMouseUp", function(self)
            local v = self:IsMouseOver() and 1 or idle
            self.icon:SetVertexColor(v, v, v, 1)
        end)
    end
    if opts.onClick and not opts.clickButton then
        local guard, click = opts.combatGuard or opts.combatClickButton, opts.onClick
        btn:SetScript(opts.combatClickButton and "PostClick" or "OnClick", function(self, ...)
            if guard and InCombatLockdown() then return end
            click(self, ...)
        end)
    end

    return btn
end

function UIKit.CreateTabButton(parent, opts)
    opts = opts or {}
    local btn = CreateFrame("Button", nil, parent)
    btn:SetHeight(opts.height or 20)

    btn._label = btn:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    btn._label:SetPoint("CENTER")
    if opts.fontPath then CJKFont(btn._label, opts.fontPath, opts.fontSize or 12, opts.fontFlags or "") end
    btn._label:SetText(opts.label or "")
    btn:SetWidth(max(opts.minWidth or 80, (btn._label:GetStringWidth() or 0) + 24))

    local surface = UIKit.CreateRoundedSurface(btn, {radius = opts.radius or 5})
    function btn:SetBackdropColor(r, g, b, a)
        surface.background:SetColorTexture(r, g, b, a)
    end
    function btn:SetBackdropBorderColor(r, g, b, a)
        if surface.SetBorderColor then
            surface:SetBorderColor(r, g, b, a)
        else
            surface:SetColors({r, g, b, a}, {surface.background:GetVertexColor()})
        end
    end

    local function chrome(field, fallback)
        local C = (QUI and QUI.GUI and QUI.GUI.Colors) or nil
        local c = (C and C[field]) or fallback
        return c[1], c[2], c[3]
    end
    -- Tab text ladder (core/theme.lua): tabNormal .55 / tabHover .85 / tabSelectedText 1.
    local function tabText(field, fallbackAlpha)
        local C = (QUI and QUI.GUI and QUI.GUI.Colors) or nil
        local c = C and C[field]
        if c then return c[1], c[2], c[3], c[4] or 1 end
        return 1, 1, 1, fallbackAlpha
    end

    function btn:SetActive(active)
        self._active = active and true or false
        local ar, ag, ab = UIKit.GetAccentColor()
        if self._active then
            self:SetBackdropColor(ar * 0.15, ag * 0.15, ab * 0.15, 1)
            self:SetBackdropBorderColor(ar, ag, ab, 0.8)
            self._label:SetTextColor(tabText("tabSelectedText", 1))
        else
            local br, bgc, bb = chrome("bg", { 0.1, 0.1, 0.1, 1 })
            local dr, dg, db = chrome("border", { 1, 1, 1, 0.1 })
            self:SetBackdropColor(br, bgc, bb, 1)
            self:SetBackdropBorderColor(dr, dg, db, 1)
            self._label:SetTextColor(tabText("tabNormal", 0.55))
        end
    end

    btn:SetScript("OnEnter", function(self)
        if not self._active then
            local ar, ag, ab = UIKit.GetAccentColor()
            self:SetBackdropBorderColor(ar * 0.7, ag * 0.7, ab * 0.7, 1)
            self._label:SetTextColor(tabText("tabHover", 0.85))
        end
    end)
    btn:SetScript("OnLeave", function(self)
        if not self._active then
            local dr, dg, db = chrome("border", { 1, 1, 1, 0.1 })
            self:SetBackdropBorderColor(dr, dg, db, 1)
            self._label:SetTextColor(tabText("tabNormal", 0.55))
        end
    end)
    if opts.onClick then btn:SetScript("OnClick", opts.onClick) end

    btn:SetActive(opts.isActive)
    return btn
end

function UIKit.CreateObjectPool(factory, resetter)
    local free = {}

    return {
        Acquire = function()
            local obj = table.remove(free)
            if not obj then
                obj = factory()
            end
            if obj and obj.Show then
                obj:Show()
            end
            return obj
        end,
        Release = function(_, obj)
            if not obj then return end
            if resetter then
                resetter(obj)
            end
            if obj.Hide then
                obj:Hide()
            end
            table.insert(free, obj)
        end,
        Available = function()
            return #free
        end,
    }
end

function UIKit.CreateAnchorProxy(sourceFrame, opts)
    opts = opts or {}
    local optCombatFreeze     = opts.combatFreeze ~= false
    local optMirrorVisibility = opts.mirrorVisibility ~= false
    local sizeResolver        = opts.sizeResolver
    local anchorResolver      = opts.anchorResolver
    local frameName           = opts.frameName
    if (opts.deferCreation) and InCombatLockdown() then return nil end

    local proxy = CreateFrame("Frame", frameName, UIParent)
    proxy:SetClampedToScreen(false)
    proxy:Show()

    local initialized = false
    local combatPending = false
    local currentSource = sourceFrame
    local lastWidth, lastHeight = 0, 0
    local lastAnchorSource = nil
    local cachedSourceScale, cachedProxyScale

    function proxy:Sync()
        local source = currentSource
        if not source then return false end
        if optMirrorVisibility then
            local visible = source.IsShown and source:IsShown()
            if visible then
                if not self:IsShown() then self:Show() end
            else
                if self:IsShown() then self:Hide() end
                return true
            end
        end
        local inCombat = InCombatLockdown()
        if optCombatFreeze and inCombat and initialized then
            combatPending = true
            return false
        end
        local w, h
        if sizeResolver then
            w, h = sizeResolver(source)
        else
            w = Helpers and Helpers.SafeToNumber(source:GetWidth(), 0) or (source:GetWidth() or 0)
            h = Helpers and Helpers.SafeToNumber(source:GetHeight(), 0) or (source:GetHeight() or 0)
        end
        w = math.max(1, w or 0)
        h = math.max(1, h or 0)
        local rawSrcScale = source:GetEffectiveScale()
        local rawPxyScale = self:GetEffectiveScale()
        local sourceScale, proxyScale
        local srcSecret = issecretvalue and issecretvalue(rawSrcScale)
        if not srcSecret and rawSrcScale then
            sourceScale = rawSrcScale
            cachedSourceScale = rawSrcScale
        else
            sourceScale = cachedSourceScale
        end
        local pxySecret = issecretvalue and issecretvalue(rawPxyScale)
        if not pxySecret and rawPxyScale then
            proxyScale = rawPxyScale
            cachedProxyScale = rawPxyScale
        else
            proxyScale = cachedProxyScale
        end
        if sourceScale and proxyScale and proxyScale > 0 and sourceScale ~= proxyScale then
            local scaleFactor = sourceScale / proxyScale
            w = w * scaleFactor
            h = h * scaleFactor
        end
        if math.abs(lastWidth - w) > 0.5 or math.abs(lastHeight - h) > 0.5 then
            local ok = ns.SafeCallMethod("defer-ooc", self, "SetSize", w, h)
            if ok then
                lastWidth, lastHeight = w, h
            else
                combatPending = true
            end
        end
        if anchorResolver then
            anchorResolver(self, source)
            lastAnchorSource = source
        elseif lastAnchorSource ~= source then
            if ns.SafeCallMethod("defer-ooc", self, "ClearAllPoints") then
                ns.SafeCallMethod("defer-ooc", self, "SetPoint", "CENTER", source, "CENTER", 0, 0)
            end
            lastAnchorSource = source
        end
        initialized = true
        if inCombat then combatPending = true end
        return true
    end

    function proxy:IsFrozen()
        return optCombatFreeze and initialized and InCombatLockdown()
    end
    function proxy:NeedsCombatRefresh() return combatPending end
    function proxy:ClearCombatPending() combatPending = false end
    function proxy:SetSourceFrame(frame)
        if currentSource == frame then return end
        currentSource = frame
        initialized = false
        lastAnchorSource = nil
        combatPending = false
    end
    function proxy:GetSourceFrame() return currentSource end

    return proxy
end

local SkinBase = UIKit
SkinBase.CHROME = Helpers.CHROME

local frameBackdrops = Helpers.CreateStateTable()
local manualBackdropData = Helpers.CreateStateTable()
local expandedPointData = Helpers.CreateStateTable()
local insetPointData = Helpers.CreateStateTable()
local customInsetPointData = Helpers.CreateStateTable()
local pixelPointData = Helpers.CreateStateTable()
local pixelBackdropData = Helpers.CreateStateTable()
local DEFAULT_BACKDROP_TEXTURE = "Interface\\Buttons\\WHITE8x8"

local BG_BOOST_BUTTON = SkinBase.CHROME.BUTTON_BOOST
local BG_BOOST_ROW = SkinBase.CHROME.SCROLLROW_BOOST
local HOVER_BRIGHTEN = 1.3

SkinBase.HOVER_BRIGHTEN = HOVER_BRIGHTEN
function SkinBase.HoverBrightenColor(r, g, b, a, factor)
    factor = factor or HOVER_BRIGHTEN
    return math.min((r or 0) * factor, 1), math.min((g or 0) * factor, 1), math.min((b or 0) * factor, 1), a
end

function SkinBase.UsePhysicalPixelScale(frame)
    if not frame then return end
    local core = GetCore()
    if not core or not core.GetPixelPerfectScale then return end
    local function Refresh(owner)
        owner:SetIgnoreParentScale(true)
        owner:SetScale(core:GetPixelPerfectScale())
    end
    Refresh(frame)
    UIKit.RegisterScaleRefresh(frame, "physicalPixelScale", Refresh)
end

function SkinBase.GetPixelSize(frame, default)
    local core = Helpers.GetCore()
    if core and type(core.GetPixelSize) == "function" then
        local px = core:GetPixelSize(frame)
        if type(px) == "number" and px > 0 then
            return px
        end
    end
    return default or 1
end

UIKit.GetPixelSize = SkinBase.GetPixelSize

local function RefreshExpandedPixelPoints(region)
    local data = expandedPointData[region]
    if not data or not data.relativeTo then return end
    local offset = (data.pixels or 1) * SkinBase.GetPixelSize(region, 1)
    region:ClearAllPoints()
    region:SetPoint("TOPLEFT", data.relativeTo, "TOPLEFT", -offset, offset)
    region:SetPoint("BOTTOMRIGHT", data.relativeTo, "BOTTOMRIGHT", offset, -offset)
end

function SkinBase.SetExpandedPixelPoints(region, relativeTo, pixels)
    if not region or not relativeTo then return end
    local data = expandedPointData[region]
    if not data then
        data = {}
        expandedPointData[region] = data
    end
    data.relativeTo = relativeTo
    data.pixels = pixels or 1
    RefreshExpandedPixelPoints(region)
    if UIKit and UIKit.RegisterScaleRefresh and not data.registered then
        UIKit.RegisterScaleRefresh(region, "skinningExpandedPixelPoints", RefreshExpandedPixelPoints)
        data.registered = true
    end
end

local function RefreshInsetPixelPoints(region)
    local data = insetPointData[region]
    if not data or not data.relativeTo then return end
    local inset = (data.pixels or 1) * SkinBase.GetPixelSize(region, 1)
    region:ClearAllPoints()
    region:SetPoint("TOPLEFT", data.relativeTo, "TOPLEFT", inset, -inset)
    region:SetPoint("BOTTOMRIGHT", data.relativeTo, "BOTTOMRIGHT", -inset, inset)
end

function SkinBase.SetInsetPixelPoints(region, relativeTo, pixels)
    if not region or not relativeTo then return end
    local data = insetPointData[region]
    if not data then
        data = {}
        insetPointData[region] = data
    end
    data.relativeTo = relativeTo
    data.pixels = pixels or 1
    RefreshInsetPixelPoints(region)
    if UIKit and UIKit.RegisterScaleRefresh and not data.registered then
        UIKit.RegisterScaleRefresh(region, "skinningInsetPixelPoints", RefreshInsetPixelPoints)
        data.registered = true
    end
end

local function RefreshCustomInsetPixelPoints(region)
    local data = customInsetPointData[region]
    if not data or not data.relativeTo then return end
    local px = SkinBase.GetPixelSize(region, 1)
    region:ClearAllPoints()
    region:SetPoint("TOPLEFT", data.relativeTo, "TOPLEFT", (data.left or 0) * px, -(data.top or 0) * px)
    region:SetPoint("BOTTOMRIGHT", data.relativeTo, "BOTTOMRIGHT", -(data.right or 0) * px, (data.bottom or 0) * px)
end

function SkinBase.SetPixelInsetPoints(region, relativeTo, left, top, right, bottom)
    if not region or not relativeTo then return end
    local data = customInsetPointData[region]
    if not data then
        data = {}
        customInsetPointData[region] = data
    end
    data.relativeTo = relativeTo
    data.left = left or 0
    data.top = top or 0
    data.right = right or 0
    data.bottom = bottom or 0
    RefreshCustomInsetPixelPoints(region)
    if UIKit and UIKit.RegisterScaleRefresh and not data.registered then
        UIKit.RegisterScaleRefresh(region, "skinningPixelInsetPoints", RefreshCustomInsetPixelPoints)
        data.registered = true
    end
end

local function RefreshPixelPoint(region)
    local data = pixelPointData[region]
    if not data then return end
    local px = SkinBase.GetPixelSize(region, 1)
    region:ClearAllPoints()
    region:SetPoint(
        data.point,
        data.relativeTo,
        data.relativePoint,
        (data.xPixels or 0) * px,
        (data.yPixels or 0) * px
    )
end

function SkinBase.SetPixelPoint(region, point, relativeTo, relativePoint, xPixels, yPixels)
    if not region or not point then return end
    local data = pixelPointData[region]
    if not data then
        data = {}
        pixelPointData[region] = data
    end
    data.point = point
    data.relativeTo = relativeTo
    data.relativePoint = relativePoint
    data.xPixels = xPixels or 0
    data.yPixels = yPixels or 0
    RefreshPixelPoint(region)
    if UIKit and UIKit.RegisterScaleRefresh and not data.registered then
        UIKit.RegisterScaleRefresh(region, "skinningPixelPoint", RefreshPixelPoint)
        data.registered = true
    end
end

function SkinBase.GetSkinColors(moduleSettings, prefix)
    local sr, sg, sb, sa = Helpers.GetSkinBorderColor(moduleSettings, prefix)
    local bgr, bgg, bgb, bga = Helpers.GetSkinBgColorWithOverride(moduleSettings, prefix)
    return sr, sg, sb, sa, bgr, bgg, bgb, bga
end

function SkinBase.GetWindowColors(moduleSettings, prefix)
    if Helpers.GetWindowColors then return Helpers.GetWindowColors(moduleSettings, prefix) end
    return SkinBase.GetSkinColors(moduleSettings, prefix)
end

-- The skin BORDER colour as a TEXT colour, luminance-floored. A custom black
-- border or "hide skin borders" (alpha 0) turned every border-coloured label
-- black / invisible. Returns border RGB at alpha 1 only when the border is
-- opaque enough (a >= 0.5) and bright enough (relative luminance >= 0.35);
-- otherwise white. Always returns alpha 1: text never inherits border alpha.
local TEXT_ACCENT_MIN_ALPHA = 0.5
local TEXT_ACCENT_MIN_LUMINANCE = 0.35
function SkinBase.GetSkinTextAccent(moduleSettings, prefix)
    local r, g, b, a = Helpers.GetSkinBorderColor(moduleSettings, prefix)
    r, g, b = tonumber(r) or 1, tonumber(g) or 1, tonumber(b) or 1
    a = tonumber(a) or 1
    local luminance = 0.2126 * r + 0.7152 * g + 0.0722 * b
    if a >= TEXT_ACCENT_MIN_ALPHA and luminance >= TEXT_ACCENT_MIN_LUMINANCE then
        return r, g, b, 1
    end
    return 1, 1, 1, 1
end

function SkinBase.GetSkinBarColor(moduleSettings, prefix)
    return Helpers.GetSkinBarColor(moduleSettings, prefix)
end

function SkinBase.GetDepthColor(tier, moduleSettings, prefix)
    local depth = SkinBase.CHROME.DEPTH[tier] or SkinBase.CHROME.DEPTH.PANEL
    local _, _, _, _, bgr, bgg, bgb = SkinBase.GetWindowColors(moduleSettings, prefix)
    bgr = bgr or SkinBase.CHROME.BG_FALLBACK[1]
    bgg = bgg or SkinBase.CHROME.BG_FALLBACK[2]
    bgb = bgb or SkinBase.CHROME.BG_FALLBACK[3]
    local boost = depth.boost
    return math.min(bgr + boost, 1), math.min(bgg + boost, 1), math.min(bgb + boost, 1), depth.alpha
end

local function ResolveChromeColor(color, fallback, defaultAlpha)
    fallback = fallback or SkinBase.CHROME.BORDER_FALLBACK
    if type(color) == "function" then
        local r, g, b, a = color()
        if type(r) == "table" then
            color = r
        elseif r ~= nil then
            return { r, g, b, a == nil and (fallback[4] or defaultAlpha or 1) or a }
        end
    end
    if type(color) == "table" then
        return {
            color[1] == nil and fallback[1] or color[1],
            color[2] == nil and fallback[2] or color[2],
            color[3] == nil and fallback[3] or color[3],
            color[4] == nil and (fallback[4] or defaultAlpha or 1) or color[4],
        }
    end
    return {
        fallback[1] or 0,
        fallback[2] or 0,
        fallback[3] or 0,
        fallback[4] == nil and (defaultAlpha or 1) or fallback[4],
    }
end

function SkinBase.GetChromePalette(opts)
    opts = opts or {}
    local sr, sg, sb, sa = SkinBase.GetSkinColors(opts.moduleSettings, opts.prefix)
    local borderFallback = opts.borderFallback or SkinBase.CHROME.BORDER_FALLBACK
    local bgFallback = opts.bgFallback or SkinBase.CHROME.BG_FALLBACK
    local wr, wg, wb, wa, wbr, wbg, wbb, wba = SkinBase.GetWindowColors(opts.moduleSettings, opts.prefix)
    local border = ResolveChromeColor(opts.borderColor or { wr, wg, wb, wa }, borderFallback, 1)
    local bg = ResolveChromeColor(opts.bgColor or { wbr, wbg, wbb, wba }, bgFallback, 0.95)
    local accentSource = opts.accentColor or opts.borderColor
    if not accentSource then
        accentSource = sr ~= nil and { sr, sg, sb, sa } or opts.accentFallback
    end
    local accent = ResolveChromeColor(accentSource, opts.accentFallback or border, 1)
    return { border = border, accent = accent, bg = bg }
end

function SkinBase.ApplyChromeBackdrop(frame, opts)
    if not frame then return nil end
    opts = opts or {}
    if opts.radius then SkinBase.SetFrameData(frame, "chromeRadius", opts.radius) end
    if opts.trackPosition ~= nil then SkinBase.SetFrameData(frame, "chromeTrackPosition", opts.trackPosition and true or false) end
    local palette = opts.palette or SkinBase.GetChromePalette(opts)
    local borderColor = ResolveChromeColor(opts.borderColor, palette.border, 1)
    local bgColor = ResolveChromeColor(opts.bgColor, palette.bg, 0.95)
    local withBackground = opts.withBackground
    if withBackground == nil then
        withBackground = opts.background
    end
    local withInsets = opts.withInsets
    if withInsets == nil then
        withInsets = withBackground
    end
    SkinBase.ApplyPixelBackdrop(
        frame,
        opts.borderPixels or SkinBase.CHROME.BORDER_PX,
        withBackground and true or false,
        withInsets and true or false,
        borderColor,
        withBackground and bgColor or nil,
        opts.bgFile,
        opts.edgeFile,
        opts.insetPixels
    )
    return palette
end

local function HideButtonTextures(button)
    if button.Border then button.Border:SetAlpha(0) end
    if button.GetNormalTexture and button:GetNormalTexture() then button:GetNormalTexture():SetAlpha(0) end
    if button.GetPushedTexture and button:GetPushedTexture() then button:GetPushedTexture():SetAlpha(0) end
    if button.GetHighlightTexture and button:GetHighlightTexture() then button:GetHighlightTexture():SetAlpha(0) end
    if button.GetDisabledTexture and button:GetDisabledTexture() then button:GetDisabledTexture():SetAlpha(0) end
end

function SkinBase.SkinChromeCloseButton(button, opts)
    return SkinBase.SkinCloseButton(button, opts)
end

local function TooltipTextHasPrintfPlaceholder(text)
    if type(text) ~= "string" then return false end
    if Helpers.IsSecretValue and Helpers.IsSecretValue(text) then return false end -- @secret-policy: reject-secret-value (caller drops the line)

    local withoutLiteralPercents = text:gsub("%%%%", "")
    return withoutLiteralPercents:find("%%[-+0#%d%.$]*[AacdeEfgGioqsuxX]") ~= nil
end

local function SanitizeSecretRestrictedTooltipText(text)
    if Helpers.IsSecretValue and Helpers.IsSecretValue(text) then
        return nil -- @secret-policy: reject-secret-value (tooltip line dropped)
    end
    if TooltipTextHasPrintfPlaceholder(text) then
        return nil
    end
    return text
end

function SkinBase.CreateSecretAwareStatPolicy(opts)
    opts = opts or {}
    local policy = {
        unit = opts.unit,
        secretsRestricted = false,
    }
    if opts.unit == "player" and type(opts.secretDetector) == "function" then
        local ok, restricted = pcall(opts.secretDetector)
        policy.secretsRestricted = ok and restricted and true or false
    end

    function policy:CanUseRichTooltip()
        return not self.secretsRestricted
    end

    function policy:ReadableNumber(value)
        if Helpers.IsSecretValue(value) then return nil end -- @secret-policy: reject-secret-value (caller substitutes its fallback)
        return tonumber(value)
    end

    function policy:GetNumber(func, fallback, ...)
        if type(func) ~= "function" then
            return fallback or 0
        end
        local ok, result = pcall(func, ...)
        if not ok then
            return fallback or 0
        end
        local value = self:ReadableNumber(result)
        if value == nil then
            return fallback or 0
        end
        return value
    end

    function policy:GetNumbers(func, ...)
        if type(func) ~= "function" then
            return 0, 0, 0, 0
        end
        local ok, a, b, c, d = pcall(func, ...)
        if not ok then
            return 0, 0, 0, 0
        end
        return self:ReadableNumber(a) or 0,
               self:ReadableNumber(b) or 0,
               self:ReadableNumber(c) or 0,
               self:ReadableNumber(d) or 0
    end

    function policy:GetRaw(func, ...)
        if type(func) ~= "function" then return nil end
        local ok, result = pcall(func, ...)
        if not ok or Helpers.IsSecretValue(result) then return nil end
        return result
    end

    function policy:ApplyTooltip(row, title, body, extraBody, richBuilder)
        if not row then return end
        row.tooltip = title
        if self:CanUseRichTooltip() then
            row.tooltip2 = body
            row.tooltip3 = extraBody
        else
            row.tooltip2 = SanitizeSecretRestrictedTooltipText(body)
            row.tooltip3 = SanitizeSecretRestrictedTooltipText(extraBody)
        end
        if self:CanUseRichTooltip() and type(richBuilder) == "function" then
            ns.SafeCall("bulkhead", richBuilder, row, self)
        end
    end

    return policy
end

local function SetTextureSource(texture, file)
    if not texture then return end
    if file == DEFAULT_BACKDROP_TEXTURE and texture.SetColorTexture then
        return
    end
    texture:SetTexture(file)
end

local function SetTextureColor(texture, file, r, g, b, a)
    if texture then
        local cr, cg, cb, ca = SafeColorChannel(r, 1), SafeColorChannel(g, 1), SafeColorChannel(b, 1), SafeColorChannel(a, 1)
        if file == DEFAULT_BACKDROP_TEXTURE and texture.SetColorTexture then
            texture:SetColorTexture(cr, cg, cb, ca)
            UIKit.DisablePixelSnap(texture)
        else
            texture:SetVertexColor(cr, cg, cb, ca)
        end
    end
end

local function ManualSetBackdropColor(self, r, g, b, a)
    self._quiBgR, self._quiBgG, self._quiBgB, self._quiBgA = r, g, b, a
    local rounded = self._quiRoundedSurface
    if rounded and SkinBase.GetFrameData(self, "chromeRadius") then
        rounded.background:SetVertexColor(r, g, b, SafeColorChannel(a, 1))
    end
    local data = manualBackdropData[self]
    if data then
        SetTextureColor(data.bg, data.bgFile, r, g, b, a)
    end
end

local function ManualSetBackdropBorderColor(self, r, g, b, a)
    self._quiBorderR, self._quiBorderG, self._quiBorderB, self._quiBorderA = r, g, b, a
    local rounded = self._quiRoundedSurface
    if rounded and SkinBase.GetFrameData(self, "chromeRadius") then
        local ca = SafeColorChannel(a, 1)
        if rounded.SetBorderColor then
            rounded:SetBorderColor(r, g, b, ca)
        else
            for _, texture in pairs(rounded.border) do texture:SetVertexColor(r, g, b, ca) end
        end
    end
    local data = manualBackdropData[self]
    if data then
        SetTextureColor(data.top, data.edgeFile, r, g, b, a)
        SetTextureColor(data.bottom, data.edgeFile, r, g, b, a)
        SetTextureColor(data.left, data.edgeFile, r, g, b, a)
        SetTextureColor(data.right, data.edgeFile, r, g, b, a)
    end
end

local function EnsureManualBackdrop(frame)
    local data = manualBackdropData[frame]
    if data then return data end

    data = { bg = frame:CreateTexture(nil, "BACKGROUND") }
    BuildEdgeTextures(frame, data, { layer = "BORDER" })
    manualBackdropData[frame] = data

    frame.SetBackdropColor = ManualSetBackdropColor
    frame.SetBackdropBorderColor = ManualSetBackdropBorderColor

    return data
end

local function ResetBorderTexture(texture, edgeFile, showBorder)
    texture:ClearAllPoints()
    if showBorder then
        SetTextureSource(texture, edgeFile)
        texture:Show()
    else
        texture:Hide()
    end
end

function SkinBase.ApplyTextureBackdrop(frame, bgFile, edgeFile, edgeSize, borderColor, bgColor, bgInset)
    if not frame then return false end

    local data = EnsureManualBackdrop(frame)
    local px = tonumber(edgeSize) or 1
    if px < 0 then px = 0 end
    local inset = bgInset
    if inset == nil then inset = px end

    if bgFile ~= false then
        bgFile = bgFile or DEFAULT_BACKDROP_TEXTURE
    end
    if edgeFile ~= false then
        edgeFile = edgeFile or DEFAULT_BACKDROP_TEXTURE
    end
    data.bgFile = bgFile
    data.edgeFile = edgeFile

    data.bg:ClearAllPoints()
    if bgFile then
        SetTextureSource(data.bg, bgFile)
        data.bg:SetPoint("TOPLEFT", frame, "TOPLEFT", inset, -inset)
        data.bg:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -inset, inset)
        data.bg:Show()
    else
        data.bg:Hide()
    end

    local showBorder = edgeFile and px > 0
    ResetBorderTexture(data.top, edgeFile, showBorder)
    ResetBorderTexture(data.bottom, edgeFile, showBorder)
    ResetBorderTexture(data.left, edgeFile, showBorder)
    ResetBorderTexture(data.right, edgeFile, showBorder)

    if showBorder then
        data.top:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, 0)
        data.top:SetPoint("TOPRIGHT", frame, "TOPRIGHT", 0, 0)
        data.top:SetHeight(px)

        data.bottom:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", 0, 0)
        data.bottom:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", 0, 0)
        data.bottom:SetHeight(px)

        data.left:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, -px)
        data.left:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", 0, px)
        data.left:SetWidth(px)

        data.right:SetPoint("TOPRIGHT", frame, "TOPRIGHT", 0, -px)
        data.right:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", 0, px)
        data.right:SetWidth(px)
    end

    if bgColor then
        frame:SetBackdropColor(bgColor[1], bgColor[2], bgColor[3], bgColor[4])
    else
        frame:SetBackdropColor(frame._quiBgR or 1, frame._quiBgG or 1, frame._quiBgB or 1, frame._quiBgA)
    end

    if borderColor then
        frame:SetBackdropBorderColor(borderColor[1], borderColor[2], borderColor[3], borderColor[4])
    else
        frame:SetBackdropBorderColor(frame._quiBorderR or 1, frame._quiBorderG or 1, frame._quiBorderB or 1, frame._quiBorderA)
    end

    return true
end

local function RefreshPixelBackdrop(frame)
    local data = pixelBackdropData[frame]
    if not data then return end

    local edgeSize = (data.borderPixels or 1) * SkinBase.GetPixelSize(frame, 1)
    local bgInset = 0
    if data.withInsets then
        local insetPixels = data.insetPixels
        if insetPixels == nil then
            insetPixels = data.borderPixels or 1
        end
        bgInset = insetPixels * SkinBase.GetPixelSize(frame, 1)
    end
    local bgColor = data.bgColor
    if not bgColor and frame._quiBgR ~= nil then
        bgColor = { frame._quiBgR, frame._quiBgG, frame._quiBgB, frame._quiBgA }
    end
    local borderColor = data.borderColor
    if not borderColor and frame._quiBorderR ~= nil then
        borderColor = { frame._quiBorderR, frame._quiBorderG, frame._quiBorderB, frame._quiBorderA }
    end

    local bgFile = data.withBackground and (data.bgFile or DEFAULT_BACKDROP_TEXTURE) or false
    local edgeFile = edgeSize > 0 and (data.edgeFile or DEFAULT_BACKDROP_TEXTURE) or false
    SkinBase.ApplyTextureBackdrop(frame, bgFile, edgeFile, edgeSize, borderColor, bgColor, bgInset)
    local radius = SkinBase.GetFrameData(frame, "chromeRadius")
    if radius and data.borderPixels >= 1 and data.borderPixels <= 8 then
        local manual = manualBackdropData[frame]
        for _, key in ipairs({ "bg", "top", "bottom", "left", "right" }) do manual[key]:Hide() end
        local surface = UIKit.CreateRoundedSurface(frame, {
            radius = radius,
            borderPixels = data.borderPixels,
            bgColor = data.withBackground and (bgColor or { 0, 0, 0, 0 }) or { 0, 0, 0, 0 },
            borderColor = borderColor or { 0, 0, 0, 0 },
            trackPosition = SkinBase.GetFrameData(frame, "chromeTrackPosition") == true,
        })
        if not surface.shown then surface:Show() end
    elseif frame._quiRoundedSurface then
        frame._quiRoundedSurface:Hide()
    end
end

function SkinBase.ApplyPixelBackdrop(frame, borderPixels, withBackground, withInsets, borderColor, bgColor, bgFile, edgeFile, insetPixels)
    if not frame then return end
    local data = pixelBackdropData[frame]
    if not data then
        data = {}
        pixelBackdropData[frame] = data
    end

    data.borderPixels = borderPixels or SkinBase.CHROME.BORDER_PX
    data.withBackground = withBackground and true or false
    data.withInsets = withInsets and true or false
    data.borderColor = borderColor
    data.bgColor = bgColor
    data.bgFile = bgFile
    data.edgeFile = edgeFile
    data.insetPixels = insetPixels

    RefreshPixelBackdrop(frame)
    if UIKit and UIKit.RegisterScaleRefresh and not data.registered then
        UIKit.RegisterScaleRefresh(frame, "skinningPixelBackdrop", RefreshPixelBackdrop)
        data.registered = true
    end
end

function SkinBase.SetBackdropColors(frame, borderColor, bgColor)
    if not frame then return end
    local data = pixelBackdropData[frame]
    if not data then
        if bgColor and frame.SetBackdropColor then
            frame:SetBackdropColor(bgColor[1], bgColor[2], bgColor[3], bgColor[4])
        end
        if borderColor and frame.SetBackdropBorderColor then
            frame:SetBackdropBorderColor(borderColor[1], borderColor[2], borderColor[3], borderColor[4])
        end
        return
    end
    if borderColor ~= nil then data.borderColor = borderColor end
    if bgColor ~= nil then data.bgColor = bgColor end
    RefreshPixelBackdrop(frame)
end

function SkinBase.CreateBackdrop(frame, sr, sg, sb, sa, bgr, bgg, bgb, bga, radius)
    if not frameBackdrops[frame] then
        local backdrop = CreateFrame("Frame", nil, frame)
        backdrop:SetAllPoints()
        backdrop:SetFrameLevel(frame:GetFrameLevel())
        backdrop:EnableMouse(false)
        frameBackdrops[frame] = backdrop
    end

    local backdrop = frameBackdrops[frame]
    if radius ~= nil then SkinBase.SetFrameData(backdrop, "chromeRadius", radius) end
    backdrop._quiBgR = bgr or SkinBase.CHROME.BG_FALLBACK[1]
    backdrop._quiBgG = bgg or SkinBase.CHROME.BG_FALLBACK[2]
    backdrop._quiBgB = bgb or SkinBase.CHROME.BG_FALLBACK[3]
    backdrop._quiBgA = bga or SkinBase.CHROME.BG_FALLBACK[4]
    backdrop._quiBorderR = sr or SkinBase.CHROME.BORDER_FALLBACK[1]
    backdrop._quiBorderG = sg or SkinBase.CHROME.BORDER_FALLBACK[2]
    backdrop._quiBorderB = sb or SkinBase.CHROME.BORDER_FALLBACK[3]
    backdrop._quiBorderA = sa or SkinBase.CHROME.BORDER_FALLBACK[4]
    SkinBase.ApplyPixelBackdrop(backdrop, 1, true, true, {
        backdrop._quiBorderR, backdrop._quiBorderG, backdrop._quiBorderB, backdrop._quiBorderA,
    }, {
        backdrop._quiBgR, backdrop._quiBgG, backdrop._quiBgB, backdrop._quiBgA,
    })
end

function SkinBase.ApplyFullBackdrop(frame, sr, sg, sb, sa, bgr, bgg, bgb, bga)
    if not frame then return end
    frame._quiBgR = bgr or SkinBase.CHROME.BG_FALLBACK[1]
    frame._quiBgG = bgg or SkinBase.CHROME.BG_FALLBACK[2]
    frame._quiBgB = bgb or SkinBase.CHROME.BG_FALLBACK[3]
    frame._quiBgA = bga or SkinBase.CHROME.BG_FALLBACK[4]
    frame._quiBorderR = sr or SkinBase.CHROME.BORDER_FALLBACK[1]
    frame._quiBorderG = sg or SkinBase.CHROME.BORDER_FALLBACK[2]
    frame._quiBorderB = sb or SkinBase.CHROME.BORDER_FALLBACK[3]
    frame._quiBorderA = sa or SkinBase.CHROME.BORDER_FALLBACK[4]
    SkinBase.ApplyPixelBackdrop(frame, 1, true, true, {
        frame._quiBorderR, frame._quiBorderG, frame._quiBorderB, frame._quiBorderA,
    }, {
        frame._quiBgR, frame._quiBgG, frame._quiBgB, frame._quiBgA,
    })
end

function SkinBase.GetBackdrop(frame)
    return frameBackdrops[frame]
end

function SkinBase.RefreshFrameBackdropColors(frame)
    if not frame then return end
    local bd = SkinBase.GetBackdrop(frame)
    if not bd then return end
    local sr, sg, sb, sa, bgr, bgg, bgb, bga = SkinBase.GetWindowColors()
    SkinBase.SetBackdropColors(bd, { sr, sg, sb, sa }, { bgr, bgg, bgb, bga })
end

local skinnedFrames = Helpers.CreateStateTable()
local styledFrames = Helpers.CreateStateTable()

function SkinBase.MarkSkinned(frame)
    skinnedFrames[frame] = true
end

function SkinBase.IsSkinned(frame)
    return skinnedFrames[frame]
end

function SkinBase.MarkStyled(frame)
    styledFrames[frame] = true
end

function SkinBase.IsStyled(frame)
    return styledFrames[frame]
end

local frameData, getFrameData = Helpers.CreateStateTable()

function SkinBase.SetFrameData(frame, key, value)
    getFrameData(frame)[key] = value
end

function SkinBase.GetFrameData(frame, key)
    local data = frameData[frame]
    return data and data[key]
end

function SkinBase.StripTextures(frame)
    if not frame then return end
    local regions = { frame:GetRegions() }
    for i = 1, #regions do
        local region = regions[i]
        if region and region:IsObjectType("Texture") then
            region:SetAlpha(0)
        end
    end
end

function SkinBase.StripTexturesExcept(frame, preserve)
    if not frame or not frame.GetNumRegions then return end
    local regions = { frame:GetRegions() }
    for i = 1, #regions do
        local region = regions[i]
        if region and region.IsObjectType and region:IsObjectType("Texture") then
            if not (preserve and preserve[region]) then
                region:SetAlpha(0)
            end
        end
    end
end

function SkinBase.HidePortraitFrameChrome(frame)
    if not frame then return end

    if frame.NineSlice then frame.NineSlice:Hide() end
    if frame.Bg then frame.Bg:Hide() end
    if frame.TopTileStreaks then frame.TopTileStreaks:Hide() end
    if frame.PortraitContainer then frame.PortraitContainer:Hide() end
    if frame.TitleContainer and frame.TitleContainer.TitleBg then
        frame.TitleContainer.TitleBg:Hide()
    end

    if frame.TopLeftCorner then frame.TopLeftCorner:Hide() end
    if frame.TopRightCorner then frame.TopRightCorner:Hide() end
    if frame.BotLeftCorner then frame.BotLeftCorner:Hide() end
    if frame.BotRightCorner then frame.BotRightCorner:Hide() end
    if frame.TopBorder then frame.TopBorder:Hide() end
    if frame.BottomBorder then frame.BottomBorder:Hide() end
    if frame.LeftBorder then frame.LeftBorder:Hide() end
    if frame.RightBorder then frame.RightBorder:Hide() end
    if frame.TitleBg then frame.TitleBg:Hide() end

    if frame.Background then frame.Background:Hide() end
    if frame.portrait then frame.portrait:Hide() end

    if frame.Inset then
        if frame.Inset.NineSlice then frame.Inset.NineSlice:Hide() end
        if frame.Inset.Bg then frame.Inset.Bg:Hide() end
    end
end

function SkinBase.SkinCloseButton(closeButton, opts)
    if not closeButton then return end
    opts = opts or {}

    HideButtonTextures(closeButton)
    SkinBase.SetFrameData(closeButton, "closeOptions", opts)

    local label = SkinBase.GetFrameData(closeButton, "closeLabel")
    if not label then
        label = closeButton:CreateFontString(nil, "OVERLAY")
        label:SetPoint("CENTER")
        SkinBase.SetFrameData(closeButton, "closeLabel", label)
        closeButton.text = label
    end
    CJKFont(label, opts.font or Helpers.GetGeneralFont() or STANDARD_TEXT_FONT, opts.fontSize or 12,
        opts.fontFlags or Helpers.GetGeneralFontOutline() or "OUTLINE")
    label:SetText(opts.label or "X")
    local textColor = ResolveChromeColor(opts.textColor, { 1, 1, 1, 0.8 }, 0.8)
    label:SetTextColor(textColor[1], textColor[2], textColor[3], textColor[4])

    if SkinBase.GetFrameData(closeButton, "closeStyled") then return end

    closeButton:HookScript("OnEnter", function(self)
        local current = SkinBase.GetFrameData(self, "closeOptions") or {}
        local ar, ag, ab = UIKit.GetAccentColor()
        local accent = ResolveChromeColor(current.accentColor, { ar, ag, ab, 1 }, 1)
        local closeLabel = SkinBase.GetFrameData(self, "closeLabel")
        if closeLabel then closeLabel:SetTextColor(accent[1], accent[2], accent[3], accent[4]) end
    end)
    closeButton:HookScript("OnLeave", function(self)
        local current = SkinBase.GetFrameData(self, "closeOptions") or {}
        local color = ResolveChromeColor(current.textColor, { 1, 1, 1, 0.8 }, 0.8)
        local closeLabel = SkinBase.GetFrameData(self, "closeLabel")
        if closeLabel then closeLabel:SetTextColor(color[1], color[2], color[3], color[4]) end
    end)

    SkinBase.SetFrameData(closeButton, "closeStyled", true)
end

local function NukeTexture(t)
    if not t then return end
    if t.SetAlpha then t:SetAlpha(0) end
    ns.SafeCallMethodIfPresent("best-effort-style", t, "SetTexture", "")
    if t.Hide then t:Hide() end
end

function SkinBase.ClampTextureHidden(tex, preserveLayout)
    if not tex then return end
    if preserveLayout then tex:SetAlpha(0) else NukeTexture(tex) end
    if tex.SetAlpha and not SkinBase.GetFrameData(tex, "qTexClamped") then
        hooksecurefunc(tex, "SetAlpha", function(self, a)
            if a and a > 0 then self:SetAlpha(0) end
        end)
        SkinBase.SetFrameData(tex, "qTexClamped", true)
    end
end

function SkinBase.ClampAllTextures(frame, preserveIcon, preservedRegion)
    if not frame or not frame.GetNumRegions then return end
    local regions = { frame:GetRegions() }
    for i = 1, #regions do
        local region = regions[i]
        if region and region ~= preservedRegion and region.IsObjectType and region:IsObjectType("Texture")
            and not (preserveIcon and (region == frame.Icon or region == frame.Mask)) then
            SkinBase.ClampTextureHidden(region, region == frame.SelectedTexture and SkinBase.GetFrameData(frame, "qTabArtClamped"))
        end
    end
end

local NINE_SLICE_PARTS = {
    "TopLeftCorner", "TopRightCorner", "BottomLeftCorner", "BottomRightCorner",
    "TopEdge", "BottomEdge", "LeftEdge", "RightEdge", "Center",
}
function SkinBase.KillNineSlice(nineSlice, durable)
    if not nineSlice then return end

    if nineSlice.GetNumRegions then
        local regions = { nineSlice:GetRegions() }
        for i = 1, #regions do
            local region = regions[i]
            if region and region.IsObjectType and region:IsObjectType("Texture") then
                if region.SetTexture then region:SetTexture(nil) end
                if region.SetShown then region:SetShown(false) end
            end
        end
    end

    for _, part in ipairs(NINE_SLICE_PARTS) do
        local tex = nineSlice[part]
        if tex then
            if tex.SetTexture then tex:SetTexture(nil) end
            if tex.SetShown then tex:SetShown(false) end
        end
    end

    nineSlice:Hide()
    if nineSlice.SetAlpha then nineSlice:SetAlpha(0) end

    if durable and nineSlice.HookScript and not SkinBase.GetFrameData(nineSlice, "qNineSliceKilled") then
        nineSlice:HookScript("OnShow", function(self) self:Hide() end)
        SkinBase.SetFrameData(nineSlice, "qNineSliceKilled", true)
    end
end

local PANEL_TAB_TEXTURES = {
    "Left", "Middle", "Right",
    "LeftActive", "MiddleActive", "RightActive",
    "LeftHighlight", "MiddleHighlight", "RightHighlight",
    "LeftDisabled", "MiddleDisabled", "RightDisabled",
}

local NORMAL_TEXT_COLOR = { 1, 1, 1, 1 }
-- Disabled label colour: the `disabled` palette rung (white .30) when the
-- theme is loaded, else the legacy grey so skinning stays independent of it.
local DISABLED_TEXT_COLOR_FALLBACK = { 0.5, 0.5, 0.5, 1 }
local function DisabledTextColor()
    local C = _G.QUI and _G.QUI.GUI and _G.QUI.GUI.Colors
    local c = C and C.disabled
    if type(c) == "table" and c[1] then return c end
    return DISABLED_TEXT_COLOR_FALLBACK
end
local buttonFontObjects = {}
local buttonFontObjCount = 0
local function ColorKey(c)
    if type(c) ~= "table" then return "def" end
    return string.format("%.2f,%.2f,%.2f,%.2f", c[1] or 1, c[2] or 1, c[3] or 1, c[4] or 1)
end
local function GetButtonFontObject(size, color)
    if not _G.CreateFont then return nil end
    size = (type(size) == "number" and size > 0) and size or 12
    local sizeKey = floor(size + 0.5)
    local key = sizeKey .. "|" .. ColorKey(color)
    local obj = buttonFontObjects[key]
    if not obj then
        buttonFontObjCount = buttonFontObjCount + 1
        obj = _G.CreateFont("QUIButtonFontObject" .. buttonFontObjCount)
        buttonFontObjects[key] = obj
    end
    local font = (Helpers.GetGeneralFont and Helpers.GetGeneralFont()) or DEFAULT_FONT
    local outline = (Helpers.GetGeneralFontOutline and Helpers.GetGeneralFontOutline()) or ""
    local family = Helpers.GetFontFamilyObject and Helpers.GetFontFamilyObject(font, sizeKey, outline)
    if family then
        obj:SetFontObject(family)
    else
        obj:SetFont(font, sizeKey, outline)
    end
    if type(color) == "table" then
        obj:SetTextColor(color[1] or 1, color[2] or 1, color[3] or 1, color[4] or 1)
    else
        obj:SetTextColor(1, 1, 1, 1)
    end
    return obj
end

local function IsGlobalFontGateOn()
    local core = GetCore()
    return (core and core.db and core.db.profile and core.db.profile.general
        and core.db.profile.general.applyGlobalFontToBlizzard) and true or false
end

local function ButtonLabel(button)
    return button.Text or (button.GetFontString and button:GetFontString())
end

-- UNGATED state colours: enabled -> color (white), disabled -> disabledColor
-- (grey). This is the part of the button contract that must hold regardless
-- of the `applyGlobalFontToBlizzard` typography preference — coupling the two
-- left buttons in Blizzard's gold/dark-grey font objects on a dark QUI
-- backdrop whenever the gate was off ("enabled button looks disabled").
function SkinBase.ApplyButtonStateColors(button, color, disabledColor)
    if not button then return end
    local fs = ButtonLabel(button)
    if not fs or not fs.SetTextColor then return end
    local c
    if button.IsEnabled and not button:IsEnabled() then
        c = disabledColor or DisabledTextColor()
    else
        c = color or NORMAL_TEXT_COLOR
    end
    if type(c) ~= "table" then c = NORMAL_TEXT_COLOR end
    fs:SetTextColor(c[1] or 1, c[2] or 1, c[3] or 1, c[4] or 1)
end

-- GATED font face + font objects. Installs QUI font objects for the normal /
-- highlight / disabled button states when the global-font preference is on.
-- The disabled object never falls back to the normal colour: a button
-- rendered through its DisabledFontObject must look disabled unless the
-- caller says otherwise (tabs pass an explicit disabledColor).
-- State colours are then applied ungated when a colour was requested.
function SkinBase.ApplyButtonFontObjects(button, opts)
    if not button then return end
    opts = opts or {}
    local fs = ButtonLabel(button)
    if IsGlobalFontGateOn() then
        local size = opts.size
        if not size and fs and fs.GetFont then
            local _, s = fs:GetFont()
            if type(s) == "number" and s > 0 then size = s end
        end
        local normalObj = GetButtonFontObject(size, opts.color)
        if normalObj then
            if button.SetNormalFontObject then button:SetNormalFontObject(normalObj) end
            if button.SetHighlightFontObject then
                local hlObj = opts.highlightColor and GetButtonFontObject(size, opts.highlightColor)
                button:SetHighlightFontObject(hlObj or normalObj)
            end
            if button.SetDisabledFontObject then
                local disObj = GetButtonFontObject(size, opts.disabledColor or DisabledTextColor())
                button:SetDisabledFontObject(disObj or normalObj)
            end
        end
        if fs then
            SkinBase.SkinFontString(fs, { fontOnly = true })
        end
    end
    if opts.color or opts.disabledColor then
        SkinBase.ApplyButtonStateColors(button, opts.color, opts.disabledColor)
    end
end

SkinBase.ApplyTabFontObjects = SkinBase.ApplyButtonFontObjects

-- Tab palette (white text, states by alpha). Sourced from GUI.Colors when the
-- options theme is loaded so both surfaces share one ladder; literal fallback
-- keeps skinning independent of the LOD options addon.
local TAB_TEXT_FALLBACK = {
    tabSelectedText = { 1, 1, 1, 1 },
    tabNormal = { 1, 1, 1, 0.55 },
    tabHover = { 1, 1, 1, 0.85 },
    disabled = { 1, 1, 1, 0.30 },
}
local function TabTextColor(key)
    local C = _G.QUI and _G.QUI.GUI and _G.QUI.GUI.Colors
    local c = C and C[key]
    if type(c) == "table" and c[1] then return c end
    return TAB_TEXT_FALLBACK[key]
end
-- "destructive" variant tint (SkinButton / SkinCategoryButton / SkinTabGroup).
local SKIN_DESTRUCTIVE_RGB = { 0.85, 0.30, 0.30 }

-- `fontOpts` carries the state colour so the installed font OBJECTS agree with
-- the label: PanelTemplates renders the SELECTED tab through its
-- DisabledFontObject (tab:Disable()), so a grey disabled object would greyed
-- out exactly the active tab.
local function ReapplyTabFont(tab, fontOpts)
    if not SkinBase.GetFrameData(tab, "skinTabFont") then return end
    SkinBase.ApplyTabFontObjects(tab, fontOpts)
    if SkinBase.GetFrameData(tab, "skinTabResizeToText") and tab.OnShow then
        tab:OnShow()
    elseif tab.UpdateTabWidth then
        tab:UpdateTabWidth()
    end
end

local function ReassertTabSkin(tab)
    if not tab or not SkinBase.GetFrameData(tab, "qTabArtClamped") then return end
    SkinBase.ClampAllTextures(tab, true, SkinBase.GetFrameData(tab, "tabUnderline"))
    local hl = tab.GetHighlightTexture and tab:GetHighlightTexture()
    if hl then SkinBase.ClampTextureHidden(hl) end
    SkinBase.RefreshTabSelected(tab, SkinBase.GetFrameData(tab, "skinTabOwner"))
end

local panelTabHooked = false
local function HookPanelTabSkin()
    if panelTabHooked then return end
    panelTabHooked = true
    if PanelTemplates_SelectTab then
        hooksecurefunc("PanelTemplates_SelectTab", function(tab) ReassertTabSkin(tab) end)
    end
    if PanelTemplates_DeselectTab then
        hooksecurefunc("PanelTemplates_DeselectTab", function(tab) ReassertTabSkin(tab) end)
    end
    if _G.PanelTemplates_SetDisabledTabState then
        hooksecurefunc("PanelTemplates_SetDisabledTabState", function(tab) ReassertTabSkin(tab) end)
    end
end

function SkinBase.RegisterTabArtClamp(tab)
    if not tab then return end
    SkinBase.SetFrameData(tab, "qTabArtClamped", true)
    SkinBase.SetFrameData(tab, "skinTabFont", true)
    HookPanelTabSkin()
end

function SkinBase.SkinTabButton(tab, opts)
    if not tab or SkinBase.IsStyled(tab) then return end
    opts = opts or {}

    SkinBase.SetFrameData(tab, "qTabArtClamped", true)
    SkinBase.ClampAllTextures(tab, true)
    local highlight = tab.GetHighlightTexture and tab:GetHighlightTexture()
    SkinBase.ClampTextureHidden(highlight)
    HookPanelTabSkin()

    local sr, sg, sb, sa = SkinBase.GetSkinColors()
    local wr, wg, wb, wa, bgr, bgg, bgb = SkinBase.GetWindowColors()
    SkinBase.CreateBackdrop(tab, wr, wg, wb, wa, bgr, bgg, bgb, 0.9, opts.radius or 5)
    local bd = SkinBase.GetBackdrop(tab)
    if bd then
        SkinBase.SetPixelInsetPoints(bd, tab, 3, 3, 3, 0)
    end

    if opts.font ~= false then
        SkinBase.SetFrameData(tab, "skinTabFont", true)
        if opts.resizeToText then SkinBase.SetFrameData(tab, "skinTabResizeToText", true) end
        ReapplyTabFont(tab)
    end

    SkinBase.SetFrameData(tab, "skinColor", { sr, sg, sb, sa })
    SkinBase.SetFrameData(tab, "windowColor", { wr, wg, wb, wa })
    SkinBase.SetFrameData(tab, "bgColor",   { bgr, bgg, bgb })
    SkinBase.MarkStyled(tab)
end

-- Selection signals are evaluated FIRST; `isDisabled` only demotes a tab that
-- no signal claims. PanelTemplates disables the selected tab, so checking the
-- disabled flag first greyed out the active tab of every skinned window.
local function IsTabSelected(tab, owner)
    -- Checked side tabs may share a window with an independent footer strip.
    local checked = SkinBase.GetFrameData(tab, "tabChecked")
    if checked ~= nil and SkinBase.GetFrameData(tab, "qTabCheckedHooked") then return checked end
    if owner then
        local tabSystem = owner.tabSystem or owner.TabSystem
        if tabSystem and tab.tabID then
            local id = tabSystem.GetSelectedTab and tabSystem:GetSelectedTab() or tabSystem.selectedTabID
            if id ~= nil then return tab.tabID == id end
        end
        local selected = (PanelTemplates_GetSelectedTab and PanelTemplates_GetSelectedTab(owner)) or owner.selectedTab
        if type(selected) == "table" then return selected == tab end
        if selected then
            local id = tab.GetID and tab:GetID()
            if id and id > 0 then return id == selected end
            if owner.Tabs and owner.Tabs[selected] then return owner.Tabs[selected] == tab end
        end
    end
    if checked ~= nil then return checked end
    if tab.IsSelected and tab:IsSelected() then return true end
    if tab.isSelected then return true end
    if tab.SelectedTexture and tab.SelectedTexture.IsShown and tab.SelectedTexture:IsShown() then
        return true
    end
    return false
end

-- 1-physical-px accent underline along the bottom edge of the tab, shown only
-- while selected. Anchored inside the backdrop border; pixel-snapped through
-- SetPixelPoint (scale-refresh registered) and Pixels().
local function EnsureTabUnderline(tab, bd)
    local underline = SkinBase.GetFrameData(tab, "tabUnderline")
    if underline then return underline end
    if not tab.CreateTexture then return nil end
    underline = tab:CreateTexture(nil, "OVERLAY")
    local function refreshGeometry()
        local px = SkinBase.GetPixelSize(tab, 1)
        underline:ClearAllPoints()
        underline:SetPoint("BOTTOMLEFT", bd, "BOTTOMLEFT", px, px)
        underline:SetPoint("BOTTOMRIGHT", bd, "BOTTOMRIGHT", -px, px)
        underline:SetHeight(px)
    end
    refreshGeometry()
    if UIKit and UIKit.RegisterScaleRefresh then
        UIKit.RegisterScaleRefresh(underline, "skinningTabUnderline", refreshGeometry)
    end
    SkinBase.SetFrameData(tab, "tabUnderline", underline)
    return underline
end

local function TabAccentColor(sc)
    local ar, ag, ab
    if Helpers.GetSkinAccentColor then ar, ag, ab = Helpers.GetSkinAccentColor() end
    if type(ar) ~= "number" then ar, ag, ab = sc[1], sc[2], sc[3] end
    return ar or 1, ag or 1, ab or 1
end

-- Icon strips retain native artwork and selection handlers. Draw the accent
-- on the exposed edge without replacing the underlying button.
function SkinBase.RefreshSideTabSelected(tab, selected, edge, inset, padding)
    local marker = SkinBase.GetFrameData(tab, "sideTabMarker")
    if not marker then
        marker = tab:CreateTexture(nil, "OVERLAY")
        SkinBase.SetFrameData(tab, "sideTabMarker", marker)
    end
    local r, g, b = TabAccentColor({ SkinBase.GetSkinColors() })
    marker:SetColorTexture(r, g, b, 1)
    marker:SetWidth(SkinBase.GetPixelSize(tab, 1))
    marker:ClearAllPoints()
    marker:SetPoint("TOP" .. edge, tab, "TOP" .. edge, inset, -padding)
    marker:SetPoint("BOTTOM" .. edge, tab, "BOTTOM" .. edge, inset, padding)
    marker:SetShown(not not selected)
    return marker
end

-- Pooled controls may hide without an OnLeave. Keep native scripts intact.
function SkinBase.HookHover(frame, refresh, stateKey)
    stateKey = stateKey or "qHover"
    local hookKey = stateKey .. "Hooked"
    if SkinBase.GetFrameData(frame, hookKey) then return end
    local function clear(self)
        if not SkinBase.GetFrameData(self, stateKey) then return end
        SkinBase.SetFrameData(self, stateKey, false)
        refresh(self, false)
    end
    frame:HookScript("OnEnter", function(self)
        if self.isDisabled or (self.IsEnabled and not self:IsEnabled()) then return end
        SkinBase.SetFrameData(self, stateKey, true)
        refresh(self, true)
    end)
    frame:HookScript("OnLeave", clear)
    frame:HookScript("OnHide", clear)
    if frame.HasScript and frame:HasScript("OnDisable") then
        frame:HookScript("OnDisable", clear)
    end
    SkinBase.SetFrameData(frame, hookKey, true)
end

function SkinBase.RefreshTabSelected(tab, owner)
    local selected = IsTabSelected(tab, owner)
    local textColor
    if selected then
        textColor = SkinBase.GetFrameData(tab, "tabSelectedTextColor") or TabTextColor("tabSelectedText")
    elseif tab.isDisabled or (tab.IsEnabled and not tab:IsEnabled()) then
        textColor = SkinBase.GetFrameData(tab, "tabDisabledTextColor") or TabTextColor("disabled")
    elseif SkinBase.GetFrameData(tab, "qTabHover") then
        textColor = TabTextColor("tabHover")
    else
        textColor = TabTextColor("tabNormal")
    end
    ReapplyTabFont(tab, { color = textColor, disabledColor = textColor, highlightColor = TabTextColor("tabHover") })

    local bd = SkinBase.GetBackdrop(tab)
    local sc = SkinBase.GetFrameData(tab, "skinColor")
    local bg = SkinBase.GetFrameData(tab, "bgColor")
    if not bd or not sc or not bg then return end

    local wc = SkinBase.GetFrameData(tab, "windowColor") or sc
    local borderColor = { wc[1] * 0.5, wc[2] * 0.5, wc[3] * 0.5, wc[4] * 0.6 }
    local bgColor = { bg[1], bg[2], bg[3], 1 }
    SkinBase.ApplyPixelBackdrop(bd, 1, true, true, borderColor, bgColor)

    if SkinBase.GetFrameData(tab, "skinTabFont") then
        local tabText = tab.Text or (tab.GetFontString and tab:GetFontString())
        if tabText and tabText.SetTextColor then
            tabText:SetTextColor(textColor[1], textColor[2], textColor[3], textColor[4] or 1)
        end
    end

    if SkinBase.GetFrameData(tab, "qTabHover") and not tab.isDisabled and not (tab.IsEnabled and not tab:IsEnabled()) then
        bd:SetBackdropBorderColor(SkinBase.HoverBrightenColor(sc[1], sc[2], sc[3], sc[4]))
    end
    local underline = EnsureTabUnderline(tab, bd)
    if underline then
        if selected then
            local ar, ag, ab = TabAccentColor(sc)
            if SkinBase.GetFrameData(tab, "tabVariant") == "destructive" then
                ar, ag, ab = SKIN_DESTRUCTIVE_RGB[1], SKIN_DESTRUCTIVE_RGB[2], SKIN_DESTRUCTIVE_RGB[3]
            end
            underline:SetColorTexture(ar, ag, ab, 1)
            underline:SetHeight(Pixels(1, tab))
            underline:Show()
        else
            underline:Hide()
        end
    end
end

local function RefreshTabHover(tab)
    SkinBase.RefreshTabSelected(tab, SkinBase.GetFrameData(tab, "skinTabOwner"))
end

local ownerTabRefreshers = Helpers.CreateStateTable()
local panelSetTabHooked = false
local function RegisterOwnerTabRefresh(owner, refreshAll)
    ownerTabRefreshers[owner] = refreshAll
    if not panelSetTabHooked and PanelTemplates_SetTab then
        hooksecurefunc("PanelTemplates_SetTab", function(frame)
            local fn = ownerTabRefreshers[frame]
            if fn then C_Timer.After(0, fn) end
        end)
        panelSetTabHooked = true
    end
    local tabSystem = owner.tabSystem or owner.TabSystem
    if tabSystem and not SkinBase.GetFrameData(tabSystem, "qTabSysHooked") then
        local function deferredRefresh()
            C_Timer.After(0, function()
                local fn = ownerTabRefreshers[owner]
                if fn then fn() end
            end)
        end
        if tabSystem.SetTab then hooksecurefunc(tabSystem, "SetTab", deferredRefresh) end
        -- TabSystemOwner:SetTab may bypass TabSystem:SetTab and call
        -- SetTabVisuallySelected directly (TabSystemOwner.lua:100).
        if tabSystem.SetTabVisuallySelected then
            hooksecurefunc(tabSystem, "SetTabVisuallySelected", deferredRefresh)
        end
        SkinBase.SetFrameData(tabSystem, "qTabSysHooked", true)
    end
end

function SkinBase.TrackCheckedTab(tab)
    if SkinBase.GetFrameData(tab, "qTabCheckedHooked") then return end
    local checked
    if tab.SelectedTexture then
        checked = tab.SelectedTexture:IsShown()
    elseif tab.GetChecked then
        checked = tab:GetChecked()
    end
    SkinBase.SetFrameData(tab, "tabChecked", not not checked)
    if tab.SetChecked then
        hooksecurefunc(tab, "SetChecked", function(self, value)
            SkinBase.SetFrameData(self, "tabChecked", not not value)
            SkinBase.RefreshTabSelected(self, SkinBase.GetFrameData(self, "skinTabOwner"))
        end)
        SkinBase.SetFrameData(tab, "qTabCheckedHooked", true)
    end
end

function SkinBase.SkinTab(tab, owner, opts)
    if not tab then return end
    opts = opts or {}
    SkinBase.SetFrameData(tab, "skinTabOwner", owner)
    -- Runtime vocabulary (SkinTabGroup opts): selectedTextColor,
    -- disabledTextColor, variant ("primary" | "destructive" underline).
    if opts.selectedTextColor ~= nil then SkinBase.SetFrameData(tab, "tabSelectedTextColor", opts.selectedTextColor) end
    if opts.disabledTextColor ~= nil then SkinBase.SetFrameData(tab, "tabDisabledTextColor", opts.disabledTextColor) end
    if opts.variant ~= nil then SkinBase.SetFrameData(tab, "tabVariant", opts.variant) end
    if tab.SetChecked and tab.SelectedTexture then SkinBase.TrackCheckedTab(tab) end
    SkinBase.SkinTabButton(tab, opts)
    if opts.radius then
        local backdrop = SkinBase.GetBackdrop(tab)
        if backdrop then SkinBase.SetFrameData(backdrop, "chromeRadius", opts.radius) end
    end
    if tab.SetTabSelected and not SkinBase.GetFrameData(tab, "qTabStateHooked") then
        hooksecurefunc(tab, "SetTabSelected", ReassertTabSkin)
        SkinBase.SetFrameData(tab, "qTabStateHooked", true)
    end
    if opts.hover ~= false then SkinBase.HookHover(tab, RefreshTabHover, "qTabHover") end
    SkinBase.RefreshTabSelected(tab, owner)
end

function SkinBase.CollectNumberedTabs(prefix, count)
    local tabs = {}
    for i = 1, count do
        local tab = _G[prefix .. "Tab" .. i]
        if tab then tabs[#tabs + 1] = tab end
    end
    return tabs
end

function SkinBase.SkinTabGroup(tabs, owner, opts)
    if not tabs or #tabs == 0 then return end
    opts = opts or {}

    for _, tab in ipairs(tabs) do
        SkinBase.SkinTab(tab, owner, opts)
    end

    local function refreshAll()
        if opts.uniform then
            local width = opts.minWidth or 90
            for _, tab in ipairs(tabs) do
                local label = tab.Text or (tab.GetFontString and tab:GetFontString())
                if label then width = math.max(width, label:GetStringWidth() + 28) end
            end
            for i, tab in ipairs(tabs) do
                tab:SetSize(width, opts.height or 28)
                if i > 1 then
                    tab:ClearAllPoints()
                    tab:SetPoint("LEFT", tabs[i - 1], "RIGHT", opts.gap or 4, 0)
                end
                local backdrop = SkinBase.GetBackdrop(tab)
                if backdrop then backdrop:ClearAllPoints(); backdrop:SetAllPoints(tab) end
                local label = tab.Text or (tab.GetFontString and tab:GetFontString())
                if label then label:ClearAllPoints(); label:SetPoint("CENTER", tab, "CENTER", 0, 0) end
            end
        end
        local previous
        for _, t in ipairs(tabs) do
            SkinBase.RefreshTabSelected(t, owner)
            if opts.dockBottom and owner and t:IsShown() then
                local px = SkinBase.GetPixelSize(t, 1)
                t:ClearAllPoints()
                if previous then
                    t:SetPoint("TOPLEFT", previous, "TOPRIGHT", -px, 0)
                else
                    t:SetPoint("TOPLEFT", opts.dockOwner or owner, "BOTTOMLEFT", opts.inset or 12, px)
                end
                t:SetHeight(opts.height or 28)
                local backdrop = SkinBase.GetBackdrop(t)
                if backdrop then SkinBase.SetPixelInsetPoints(backdrop, t, 0, 0, 0, 0) end
                local join = SkinBase.GetFrameData(t, "tabWindowJoin")
                if not join then
                    join = backdrop:CreateTexture(nil, "OVERLAY")
                    SkinBase.SetFrameData(t, "tabWindowJoin", join)
                end
                join:ClearAllPoints()
                join:SetPoint("TOPLEFT", t, "TOPLEFT", px, px)
                join:SetPoint("TOPRIGHT", t, "TOPRIGHT", -px, px)
                join:SetHeight(7)
                local bg = SkinBase.GetFrameData(t, "bgColor")
                join:SetColorTexture(bg[1], bg[2], bg[3], 1)
                previous = t
            end
        end
    end

    for _, tab in ipairs(tabs) do
        if not SkinBase.GetFrameData(tab, "qTabSelHooked") then
            local script = tab.HasScript and not tab:HasScript("OnClick") and "OnMouseUp" or "OnClick"
            tab:HookScript(script, refreshAll)
            SkinBase.SetFrameData(tab, "qTabSelHooked", true)
        end
    end

    if owner then
        RegisterOwnerTabRefresh(owner, refreshAll)
        if opts.dockBottom and not SkinBase.GetFrameData(owner, "qDockedTabsShowHooked") then
            owner:HookScript("OnShow", function(self)
                local refresh = ownerTabRefreshers[self]
                if refresh then refresh() end
            end)
            SkinBase.SetFrameData(owner, "qDockedTabsShowHooked", true)
        end
    end

    refreshAll()
end

function SkinBase.RefreshTabGroup(tabs, owner)
    if not tabs then return end
    local sr, sg, sb, sa = SkinBase.GetSkinColors()
    local wr, wg, wb, wa, bgr, bgg, bgb = SkinBase.GetWindowColors()
    for _, tab in ipairs(tabs) do
        SkinBase.SetFrameData(tab, "skinColor", { sr, sg, sb, sa })
        SkinBase.SetFrameData(tab, "windowColor", { wr, wg, wb, wa })
        SkinBase.SetFrameData(tab, "bgColor", { bgr, bgg, bgb })
    end
    for _, tab in ipairs(tabs) do
        SkinBase.RefreshTabSelected(tab, owner)
    end
end

local scrollBoxAcquiredCallbacks = Helpers.CreateStateTable()

function SkinBase.ForEachScrollBoxFrame(scrollBox, callback)
    local okView, hasView = ns.SafeCallMethodIfPresent("best-effort-style", scrollBox, "HasView")
    if okView and not hasView then return end
    return ns.SafeCallMethodIfPresent("best-effort-style", scrollBox, "ForEachFrame", callback)
end

function SkinBase.HookScrollBoxAcquired(scrollBox, callback, opts)
    if not scrollBox or type(callback) ~= "function" then return end
    if not ScrollUtil or not ScrollUtil.AddAcquiredFrameCallback then return end

    local callbacks = scrollBoxAcquiredCallbacks[scrollBox]
    if not callbacks then
        callbacks = {}
        scrollBoxAcquiredCallbacks[scrollBox] = callbacks
    end
    local entry = {
        callback = callback,
        sync = opts and opts.sync == true,
    }
    callbacks[#callbacks + 1] = entry

    C_Timer.After(0, function()
        SkinBase.ForEachScrollBoxFrame(scrollBox, callback)
    end)

    if SkinBase.GetFrameData(scrollBox, "qScrollHooked") then return end

    ScrollUtil.AddAcquiredFrameCallback(scrollBox, function(_, frame)
        local list = scrollBoxAcquiredCallbacks[scrollBox]
        if not list then return end
        for _, item in ipairs(list) do
            if item.sync then
                item.callback(frame)
            else
                C_Timer.After(0, function()
                    item.callback(frame)
                end)
            end
        end
    end, scrollBox)

    SkinBase.SetFrameData(scrollBox, "qScrollHooked", true)
end

function SkinBase.LockPooledRowText(row, depth)
    if not row or SkinBase.GetFrameData(row, "qListRowFonted") then return end
    SkinBase.SkinFrameText(row, { recurse = true })
    SkinBase.LockFrameTextObjects(row, depth or 3)
    SkinBase.SetFrameData(row, "qListRowFonted", true)
end

function SkinBase.HookScrollBoxRowFonts(scrollBox, depth)
    if not scrollBox then return end
    SkinBase.HookScrollBoxAcquired(scrollBox, function(row)
        if not row or SkinBase.GetFrameData(row, "qListRowFonted") then return end
        SkinBase.LockPooledRowText(row, depth or 3)
    end, { sync = true })
end

function SkinBase.IsAddOnFullyLoaded(addonName)
    if not C_AddOns or not C_AddOns.IsAddOnLoaded then return false end
    local loadedOrLoading, loaded = C_AddOns.IsAddOnLoaded(addonName)
    if loaded ~= nil then return loaded end
    return loadedOrLoading == true
end

local deferredShownFrames = setmetatable({}, { __mode = "k" })

function SkinBase.DeferUntilShown(frame, callback, opts)
    local deferInCombat = opts and opts.deferInCombat == true
    local state = SkinBase.GetFrameData(frame, "deferredUntilShown")
    local function flushPending()
        if not frame:IsShown() then return end
        -- Live disable: retain pending callbacks so re-enabling skinning
        -- later still skins the frame on its next show (or live FlushDeferredShown).
        if ns.IsSkinningEnabled and not ns.IsSkinningEnabled() then return end
        local inCombat = InCombatLockdown and InCombatLockdown()
        local list = {}
        local order = state.order
        local stillWaiting = false
        for i = 1, #order do
            local pending = order[i]
            local cfg = state.pending[pending]
            if cfg ~= nil then
                if not (inCombat and cfg == "combat") then
                    list[#list + 1] = { fn = pending, cfg = cfg }
                else
                    stillWaiting = true
                    if SkinBase.DeferOutOfCombat then
                        SkinBase.DeferOutOfCombat(state, flushPending)
                    end
                end
            end
        end
        for i = 1, #list do
            local item = list[i]
            state.pending[item.fn] = nil
            local res = item.fn()
            if res == false then
                state.pending[item.fn] = item.cfg
                stillWaiting = true
            end
        end
        if not stillWaiting and next(state.pending) == nil then
            deferredShownFrames[frame] = nil
        end
    end

    local entryFlag = deferInCombat and "combat" or true
    if frame:IsShown() then
        if deferInCombat and InCombatLockdown and InCombatLockdown() then
            if not state then
                state = { pending = {}, order = {}, inOrder = {}, flush = flushPending }
                SkinBase.SetFrameData(frame, "deferredUntilShown", state)
                frame:HookScript("OnShow", flushPending)
            end
            if not state.inOrder[callback] then
                state.inOrder[callback] = true
                state.order[#state.order + 1] = callback
            end
            state.pending[callback] = entryFlag
            deferredShownFrames[frame] = state.flush
            if SkinBase.DeferOutOfCombat then
                SkinBase.DeferOutOfCombat(state, state.flush)
            end
            return true
        end
        if state then state.pending[callback] = nil end
        return false
    end
    if not state then
        state = { pending = {}, order = {}, inOrder = {}, flush = flushPending }
        SkinBase.SetFrameData(frame, "deferredUntilShown", state)
        frame:HookScript("OnShow", flushPending)
    end
    if not state.inOrder[callback] then
        state.inOrder[callback] = true
        state.order[#state.order + 1] = callback
    end
    state.pending[callback] = entryFlag
    deferredShownFrames[frame] = state.flush
    return true
end

function SkinBase.FlushDeferredShown()
    local snapshot = {}
    for frame, flush in pairs(deferredShownFrames) do
        if frame and frame.IsShown and frame:IsShown() and type(flush) == "function" then
            snapshot[#snapshot + 1] = flush
        end
    end
    for i = 1, #snapshot do
        snapshot[i]()
    end
end

do
    local addonLoadedWatcher = nil
    local addonLoadedListeners = {}
    local addonLoadedListening = false

    local function GetActiveProfile()
        local getCore = Helpers and Helpers.GetCore
        if getCore then
            local core = getCore()
            if core and core.db and core.db.profile then
                return core.db.profile
            end
        end
        local qui = _G.QUI
        return qui and qui.db and qui.db.profile
    end

    local function IsGeneralFlagEnabled(profile, key, defaultOn)
        local general = profile and profile.general
        if not general then
            return defaultOn == true
        end
        local val = general[key]
        if val == nil then
            return defaultOn == true
        end
        return val and true or false
    end

    function SkinBase.EvaluateSettingGate(gate, profile)
        if gate == nil then
            return true
        end
        local gateType = type(gate)
        if gateType == "function" then
            return gate(profile) and true or false
        elseif gateType == "string" then
            return IsGeneralFlagEnabled(profile, gate, false)
        elseif gateType == "table" then
            if type(gate.key) == "string" then
                return IsGeneralFlagEnabled(profile, gate.key, gate.defaultOn == true)
            end
            for i = 1, #gate do
                if SkinBase.EvaluateSettingGate(gate[i], profile) then
                    return true
                end
            end
            return false
        end
        return true
    end

    local function IsStandaloneCallbackEnabled(opts)
        if (not opts or opts.gateSkinning ~= false) and ns.IsSkinningEnabled and not ns.IsSkinningEnabled() then
            return false
        end
        if opts and opts.settingKey ~= nil then
            local profile = GetActiveProfile()
            if profile and not SkinBase.EvaluateSettingGate(opts.settingKey, profile) then
                return false
            end
        end
        return true
    end

    local function DispatchAddonCallback(callback, delay, opts)
        if type(callback) ~= "function" then return end
        if not IsStandaloneCallbackEnabled(opts) then return end

        local schedule
        local function run()
            if not IsStandaloneCallbackEnabled(opts) then return end
            if opts and opts.deferInCombat and InCombatLockdown and InCombatLockdown() then
                SkinBase.DeferOutOfCombat(opts.combatKey or callback, schedule)
                return
            end
            callback()
        end
        schedule = function()
            if opts and opts.deferInCombat and InCombatLockdown and InCombatLockdown() then
                SkinBase.DeferOutOfCombat(opts.combatKey or callback, schedule)
                return
            end
            delay = delay or 0
            if ns.RunAfterFirstFrame then
                ns.RunAfterFirstFrame(run, delay)
            elseif delay > 0 then
                C_Timer.After(delay, run)
            else
                run()
            end
        end
        if opts and opts.deferInCombat and InCombatLockdown and InCombatLockdown() then
            SkinBase.DeferOutOfCombat(opts.combatKey or callback, schedule)
            return
        end
        schedule()
    end

    local function EnsureAddonLoadedWatcher()
        if addonLoadedWatcher then return addonLoadedWatcher end
        addonLoadedWatcher = CreateFrame("Frame")
        addonLoadedWatcher:SetScript("OnEvent", function(self, _, name)
            local list = addonLoadedListeners[name]
            if not list then return end
            addonLoadedListeners[name] = nil
            if next(addonLoadedListeners) == nil and addonLoadedListening then
                self:UnregisterEvent("ADDON_LOADED")
                addonLoadedListening = false
            end
            for i = 1, #list do
                local entry = list[i]
                DispatchAddonCallback(entry.callback, entry.delay, entry.opts)
            end
        end)
        return addonLoadedWatcher
    end

    function SkinBase.DeferOutOfCombat(key, callback)
        ns.CombatQueue.RunOrQueue(key, callback, "deferred")
    end

    function SkinBase.OnAddOnLoaded(addonName, callback, delay, opts)
        if type(addonName) ~= "string" or type(callback) ~= "function" then return end
        local dispatcher = ns.SkinDispatcher
        if dispatcher and type(dispatcher.RegisterAddonCallback) == "function" then
            return dispatcher:RegisterAddonCallback(addonName, callback, delay, opts)
        end

        if SkinBase.IsAddOnFullyLoaded(addonName) then
            DispatchAddonCallback(callback, delay, opts)
            return
        end

        local list = addonLoadedListeners[addonName]
        if not list then
            list = {}
            addonLoadedListeners[addonName] = list
        end
        list[#list + 1] = {
            callback = callback,
            delay = delay or 0,
            opts = opts,
        }

        local watcher = EnsureAddonLoadedWatcher()
        if not addonLoadedListening then
            watcher:RegisterEvent("ADDON_LOADED")
            addonLoadedListening = true
        end
    end

    function SkinBase.RegisterSkinRefresh(name, def, opts)
        if not name or type(def) ~= "table" then return end
        local dispatcher = ns.SkinDispatcher
        if dispatcher and type(dispatcher.RegisterLazyRefresh) == "function" then
            return dispatcher:RegisterLazyRefresh(name, def, opts)
        end
        if ns.Registry and type(ns.Registry.Register) == "function" then
            ns.Registry:Register(name, def)
        end
    end

    function SkinBase.RegisterAddonSkinner(key, spec)
        if type(key) ~= "string" or type(spec) ~= "table" then return end
        local dispatcher = ns.SkinDispatcher
        if dispatcher and type(dispatcher.RegisterAddonSkinner) == "function" then
            return dispatcher:RegisterAddonSkinner(key, spec)
        end
        local addons = spec.addons
        if type(addons) == "string" then
            addons = { addons }
        end
        if type(addons) == "table" and type(spec.init) == "function" then
            for i = 1, #addons do
                SkinBase.OnAddOnLoaded(addons[i], function()
                    spec.init(addons[i])
                end, spec.delay or 0, {
                    settingKey = spec.settingKey,
                    deferInCombat = spec.deferInCombat,
                    gateSkinning = spec.gateSkinning,
                    combatKey = key .. ":" .. addons[i],
                })
            end
        end
        if type(spec.refresh) == "function" and ns.Registry then
            ns.Registry:Register(spec.registryName or key, {
                refresh = spec.refresh,
                priority = spec.priority or 80,
                group = spec.group or "skinning",
                importCategories = spec.importCategories or { "skinning", "theme" },
            })
        end
    end
end

local function HoverEnter(self)
    local bd = SkinBase.GetBackdrop(self)
    local sc = SkinBase.GetFrameData(self, "skinColor")
    if bd and sc then
        bd:SetBackdropBorderColor(SkinBase.HoverBrightenColor(sc[1], sc[2], sc[3], 1))
    end
end

local function HoverLeave(self)
    local bd = SkinBase.GetBackdrop(self)
    local sc = SkinBase.GetFrameData(self, "skinColor")
    if not SkinBase.GetFrameData(self, "skinVariant") then
        sc = SkinBase.GetFrameData(self, "windowColor") or sc
    end
    if bd and sc then
        bd:SetBackdropBorderColor(sc[1], sc[2], sc[3], sc[4])
    end
end

function SkinBase.SetRowHovered(frame, hovered)
    if not frame then return end
    if hovered then HoverEnter(frame) else HoverLeave(frame) end
end

local function AttachHover(frame)
    SkinBase.HookHover(frame, SkinBase.SetRowHovered)
end

local function CategoryHover(button, hovered)
    if hovered then HoverEnter(button) else SkinBase.RefreshCategorySelected(button) end
end

function SkinBase.SkinFontString(fontString, opts)
    if not fontString or not fontString.SetFont then return end
    opts = opts or {}

    local font = opts.font or (Helpers.GetGeneralFont and Helpers.GetGeneralFont()) or STANDARD_TEXT_FONT
    local outline = opts.outline
    if outline == nil then
        outline = (Helpers.GetGeneralFontOutline and Helpers.GetGeneralFontOutline()) or ""
    end

    local size = opts.size
    if not size and fontString.GetFont then
        local _, curSize = fontString:GetFont()
        if type(curSize) == "number" and curSize > 0 then
            size = curSize
        end
    end
    size = size or 12

    CJKFont(fontString, font, size, outline)
    if opts.fontOnly then return end

    if fontString.SetTextColor then
        local c = opts.color
        if type(c) == "table" then
            fontString:SetTextColor(c[1] or 1, c[2] or 1, c[3] or 1, c[4] or 1)
        else
            fontString:SetTextColor(1, 1, 1, 1)
        end
    end
end

local function SafeWalkSkip(frame)
    if not frame then return true end
    if frame.IsForbidden and frame:IsForbidden() then return true end
    if frame.widgetType or frame.RegisterForWidgetSet then return true end
    return false
end
local function SafeRegions(frame)
    local ok, r = pcall(function() return { frame:GetRegions() } end)
    return ok and r or nil
end
local function SafeChildren(frame)
    local ok, c = pcall(function() return { frame:GetChildren() } end)
    return ok and c or nil
end

function SkinBase.SkinFrameText(frame, opts)
    if not frame then return end
    opts = opts or {}
    local fontOpts = opts.chrome and { color = opts.color } or { fontOnly = true }

    if SafeWalkSkip(frame) then return end

    local regions = frame.GetRegions and SafeRegions(frame)
    if regions then
        for _, region in ipairs(regions) do
            if region and region.GetObjectType and region:GetObjectType() == "FontString" then
                SkinBase.SkinFontString(region, fontOpts)
            end
        end
    end

    if opts.recurse and frame.GetChildren then
        local depth = opts.maxDepth or 6
        if depth > 0 then
            local children = SafeChildren(frame)
            if children then
                for _, child in ipairs(children) do
                    SkinBase.SkinFrameText(child, {
                        recurse = true,
                        maxDepth = depth - 1,
                        chrome = opts.chrome,
                        color = opts.color,
                    })
                end
            end
        end
    end
end

function SkinBase.LockFontObject(obj, opts)
    if not obj or SkinBase.GetFrameData(obj, "qFontLocked") then return end
    opts = opts or { fontOnly = true }

    if obj.SetFontObject and obj.SetFont then
        local styling = false
        hooksecurefunc(obj, "SetFontObject", function(self)
            if styling or (opts.guard and not opts.guard(self)) then return end
            styling = true
            local ok, err = pcall(SkinBase.SkinFontString, self, opts)
            styling = false
            if not ok then error(err, 0) end
        end)
    end

    local function LockButtonStateSetter(methodName)
        if obj[methodName] then
            hooksecurefunc(obj, methodName, function(self)
                if opts.guard and not opts.guard(self) then return end
                local fs = self.GetFontString and self:GetFontString()
                if fs then SkinBase.SkinFontString(fs, opts) end
            end)
        end
    end
    LockButtonStateSetter("SetNormalFontObject")
    LockButtonStateSetter("SetHighlightFontObject")
    LockButtonStateSetter("SetDisabledFontObject")

    SkinBase.SetFrameData(obj, "qFontLocked", true)
end

function SkinBase.LockFrameTextObjects(frame, maxDepth, opts)
    if not frame then return end
    maxDepth = maxDepth or 4
    opts = opts or { fontOnly = true }
    if frame.GetObjectType and frame:GetObjectType() == "Button" and frame.SetNormalFontObject then
        SkinBase.LockFontObject(frame, opts)
    end
    if SafeWalkSkip(frame) then return end
    local regions = frame.GetRegions and SafeRegions(frame)
    if regions then
        for _, region in ipairs(regions) do
            if region and region.GetObjectType and region:GetObjectType() == "FontString" then
                SkinBase.LockFontObject(region, opts)
            end
        end
    end
    if maxDepth > 0 and frame.GetChildren then
        local children = SafeChildren(frame)
        if children then
            for _, child in ipairs(children) do
                SkinBase.LockFrameTextObjects(child, maxDepth - 1, opts)
            end
        end
    end
end

function SkinBase.ApplyButtonFontObjectsDeep(frame, maxDepth)
    if not frame then return end
    maxDepth = maxDepth or 4
    if SafeWalkSkip(frame) then return end
    if frame.GetObjectType then
        local ok, t = pcall(frame.GetObjectType, frame)
        if not ok then return end
        if (t == "Button" or t == "CheckButton")
            and frame.GetFontString and frame:GetFontString()
            and not SkinBase.GetFrameData(frame, "qBtnFontDriven") then
            SkinBase.ApplyButtonFontObjects(frame)
            SkinBase.SetFrameData(frame, "qBtnFontDriven", true)
        end
    end
    if maxDepth > 0 and frame.GetChildren then
        local children = SafeChildren(frame)
        if children then
            for _, child in ipairs(children) do
                SkinBase.ApplyButtonFontObjectsDeep(child, maxDepth - 1)
            end
        end
    end
end

function SkinBase.LockDropdownText(dropdown, maxDepth)
    if not dropdown then return end
    local text = dropdown.Text or (dropdown.GetFontString and dropdown:GetFontString())
    if text then
        SkinBase.SkinFontString(text, { fontOnly = true })
        SkinBase.LockFontObject(text, { fontOnly = true })
    end
    SkinBase.LockFrameTextObjects(dropdown, maxDepth or 2)
end

local function GetLabelFontString(frame)
    if not frame then return nil end
    if frame.GetFontString then
        local fs = frame:GetFontString()
        if fs then return fs end
    end
    return frame.Text
end

local function SetFontStringColor(fs, color)
    if not fs or not fs.SetTextColor or type(color) ~= "table" then return end
    fs:SetTextColor(color[1] or 1, color[2] or 1, color[3] or 1, color[4] or 1)
end

local BUTTON_ART_KEYS = {
    "Left", "Right", "Middle", "Center",
    "NormalTexture", "HighlightTexture", "PushedTexture", "DisabledTexture",
}

local function SuppressButtonArt(button)
    if not button then return end
    for _, key in ipairs(BUTTON_ART_KEYS) do
        local tex = button[key]
        if tex and tex.SetAlpha then tex:SetAlpha(0) end
    end
    local highlight = button.GetHighlightTexture and button:GetHighlightTexture()
    if highlight then highlight:SetAlpha(0) end
    local pushed = button.GetPushedTexture and button:GetPushedTexture()
    if pushed then pushed:SetAlpha(0) end
    local normal = button.GetNormalTexture and button:GetNormalTexture()
    if normal then normal:SetAlpha(0) end
    local disabled = button.GetDisabledTexture and button:GetDisabledTexture()
    if disabled then disabled:SetAlpha(0) end
end

-- Runtime skin vocabulary shared by SkinButton / SkinCategoryButton /
-- SkinTabGroup: `variant` ("primary" -> accent border, "destructive" -> red
-- border), `selectedTextColor`, `disabledTextColor`.
local function SkinVariantRGB(variant, sc)
    if variant == "destructive" then
        return SKIN_DESTRUCTIVE_RGB[1], SKIN_DESTRUCTIVE_RGB[2], SKIN_DESTRUCTIVE_RGB[3]
    elseif variant == "primary" then
        return TabAccentColor(sc or { 1, 1, 1, 1 })
    end
    return nil
end

local function IsSkinButtonSelected(button)
    local flag = SkinBase.GetFrameData(button, "skinSelected")
    if flag ~= nil then return flag and true or false end
    if button.IsSelected and button:IsSelected() then return true end
    return button.isSelected and true or false
end

-- Variant border: re-tints the backdrop border and the stored `skinColor`
-- (which the hover brighten reads) so the tint survives OnEnter/OnLeave.
-- Applied on skin, on theme refresh and on SetButtonVariant — never from the
-- per-hover refresh, which would undo the hover brighten.
local function ApplyButtonVariantBorder(button)
    local variant = SkinBase.GetFrameData(button, "skinVariant")
    local bd = SkinBase.GetBackdrop(button)
    local sc = SkinBase.GetFrameData(button, "skinColor")
    if not variant or not bd or not sc then return end
    local r, g, b = SkinVariantRGB(variant, sc)
    if not r then return end
    local color = { r, g, b, sc[4] or 1 }
    SkinBase.SetFrameData(button, "skinColor", color)
    SkinBase.SetBackdropColors(bd, color, nil)
end

function SkinBase.SetButtonVariant(button, variant)
    if not button then return end
    SkinBase.SetFrameData(button, "skinVariant", variant)
    if not variant then
        local sr, sg, sb, sa = SkinBase.GetSkinColors()
        local wr, wg, wb, wa = SkinBase.GetWindowColors()
        local bd = SkinBase.GetBackdrop(button)
        SkinBase.SetFrameData(button, "skinColor", { sr, sg, sb, sa })
        SkinBase.SetFrameData(button, "windowColor", { wr, wg, wb, wa })
        if bd then SkinBase.SetBackdropColors(bd, { wr, wg, wb, wa }, nil) end
        return
    end
    ApplyButtonVariantBorder(button)
end

function SkinBase.SetButtonSelected(button, selected)
    if not button then return end
    SkinBase.SetFrameData(button, "skinSelected", selected and true or false)
    SkinBase.RefreshButtonVisualState(button)
end

function SkinBase.RefreshButtonVisualState(button)
    if not button then return end
    SuppressButtonArt(button)

    if not SkinBase.GetFrameData(button, "skinFont") then return end

    local color = SkinBase.GetFrameData(button, "skinFontColor") or NORMAL_TEXT_COLOR
    if IsSkinButtonSelected(button) then
        color = SkinBase.GetFrameData(button, "skinSelectedTextColor") or NORMAL_TEXT_COLOR
    end
    local disabledColor = SkinBase.GetFrameData(button, "skinFontDisabledColor") or DisabledTextColor()
    -- Font face/objects are gated on the typography preference inside
    -- ApplyButtonFontObjects; the state colours below are always applied.
    SkinBase.ApplyButtonFontObjects(button, { color = color, disabledColor = disabledColor })
    SkinBase.ApplyButtonStateColors(button, color, disabledColor)
end

-- OnEnter/OnLeave: the engine swaps to the Highlight font object on hover and
-- back on leave, re-applying that object's colour; re-assert ours after both.
local BUTTON_STATE_SCRIPTS = { "OnShow", "OnEnable", "OnDisable", "OnMouseDown", "OnMouseUp", "OnEnter", "OnLeave" }

local function HookButtonVisualState(button)
    if not button or not button.HookScript or SkinBase.GetFrameData(button, "qButtonVisualStateHooked") then return end
    for _, script in ipairs(BUTTON_STATE_SCRIPTS) do
        button:HookScript(script, SkinBase.RefreshButtonVisualState)
    end
    SkinBase.SetFrameData(button, "qButtonVisualStateHooked", true)
end

function SkinBase.SkinButton(button, opts)
    if not button or SkinBase.IsStyled(button) then return end
    opts = opts or {}
    local ar, ag, ab, aa = SkinBase.GetSkinColors()
    local sr, sg, sb, sa, bgr, bgg, bgb = SkinBase.GetWindowColors()
    local boost = opts.bgBoost or BG_BOOST_BUTTON

    if opts.strip then
        SkinBase.StripTextures(button)
    else
        SuppressButtonArt(button)
    end

    SkinBase.CreateBackdrop(button, sr, sg, sb, sa,
        math.min(bgr + boost, 1), math.min(bgg + boost, 1), math.min(bgb + boost, 1), 1, opts.radius or 5)
    if opts.belowChildren then
        local bd = SkinBase.GetBackdrop(button)
        if bd then bd:SetFrameLevel(math.max(0, button:GetFrameLevel() - 1)) end
    end
    SkinBase.SetFrameData(button, "windowColor", { sr, sg, sb, sa })
    SkinBase.SetFrameData(button, "skinColor", { ar, ag, ab, aa })
    SkinBase.SetFrameData(button, "skinKind", "button")
    SkinBase.SetFrameData(button, "bgBoost", boost)
    if opts.variant then
        SkinBase.SetFrameData(button, "skinVariant", opts.variant)
        ApplyButtonVariantBorder(button)
    end
    if opts.isSelected ~= nil then
        SkinBase.SetFrameData(button, "skinSelected", opts.isSelected and true or false)
    end
    if opts.font ~= false then
        local fontColor = opts.fontColor or NORMAL_TEXT_COLOR
        local disabledColor = opts.disabledTextColor or opts.disabledFontColor or DisabledTextColor()
        SkinBase.SetFrameData(button, "skinFont", true)
        SkinBase.SetFrameData(button, "skinFontColor", fontColor)
        SkinBase.SetFrameData(button, "skinSelectedTextColor", opts.selectedTextColor)
        SkinBase.SetFrameData(button, "skinFontDisabledColor", disabledColor)
        SkinBase.ApplyButtonFontObjects(button, { color = fontColor, disabledColor = disabledColor })
    end
    if opts.hover ~= false then AttachHover(button) end
    HookButtonVisualState(button)
    SkinBase.RefreshButtonVisualState(button)
    SkinBase.MarkStyled(button)
end

function SkinBase.SkinEditBox(editBox, opts)
    if not editBox or SkinBase.IsStyled(editBox) then return end
    opts = opts or {}
    local sr, sg, sb, sa, bgr, bgg, bgb, bga = SkinBase.GetWindowColors()
    if opts.borderAlpha then sa = sa * opts.borderAlpha end
    if opts.bgAlpha then bga = opts.bgAlpha end
    SkinBase.StripTextures(editBox)
    SkinBase.CreateBackdrop(editBox, sr, sg, sb, sa, bgr, bgg, bgb, bga, opts.radius or 4)
    SkinBase.SetFrameData(editBox, "skinColor", { sr, sg, sb, sa })
    SkinBase.SetFrameData(editBox, "skinKind", "editbox")
    if opts.font ~= false then
        SkinBase.SetFrameData(editBox, "skinFont", true)
        SkinBase.SetFrameData(editBox, "skinFontColor", opts.fontColor)
        SkinBase.SkinFontString(editBox, { color = opts.fontColor })
        SkinBase.LockFontObject(editBox, { fontOnly = true })
    end
    SkinBase.MarkStyled(editBox)
end

-- For selection textures Blizzard shows/hides on pooled rows. Leave visibility
-- alone. Alpha-driven highlights (auction results) own their opacity instead.
function SkinBase.SkinRowSelection(row, texture)
    if not texture then return end
    local r, g, b = SkinBase.GetSkinColors()
    texture:ClearAllPoints()
    texture:SetAllPoints(row)
    if texture.SetDrawLayer then texture:SetDrawLayer("ARTWORK", -1) end
    if texture.SetBlendMode then texture:SetBlendMode("BLEND") end
    texture:SetColorTexture(r, g, b, 0.35)
    texture:SetAlpha(1)
    SkinBase.RoundBarTexture(row, texture)
end

function SkinBase.SkinScrollRow(row, opts)
    if not row or SkinBase.IsStyled(row) then return end
    opts = opts or {}
    local ar, ag, ab, aa = SkinBase.GetSkinColors()
    local sr, sg, sb, sa, bgr, bgg, bgb = SkinBase.GetWindowColors()
    local boost = opts.bgBoost or BG_BOOST_ROW
    local borderAlphaMult = opts.borderAlphaMult or 0.5
    local bgAlpha = opts.bgAlpha or 0.6

    SkinBase.StripTextures(row)
    SkinBase.CreateBackdrop(row, sr, sg, sb, sa * borderAlphaMult,
        math.min(bgr + boost, 1), math.min(bgg + boost, 1), math.min(bgb + boost, 1), bgAlpha, opts.radius or 4)
    SkinBase.SetFrameData(row, "windowColor", { sr, sg, sb, sa * borderAlphaMult })
    SkinBase.SetFrameData(row, "skinColor", { ar, ag, ab, aa * borderAlphaMult })
    SkinBase.SetFrameData(row, "skinKind", "row")
    SkinBase.SetFrameData(row, "bgBoost", boost)
    SkinBase.SetFrameData(row, "bgAlpha", bgAlpha)
    SkinBase.SetFrameData(row, "borderAlphaMult", borderAlphaMult)
    if opts.hover ~= false then AttachHover(row) end
    SkinBase.MarkStyled(row)
end

function SkinBase.SkinIcon(icon, opts)
    if not icon or not icon.SetTexCoord then return end
    opts = opts or {}
    if opts.crop ~= false then
        icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    end

    local host = opts.parent or (icon.GetParent and icon:GetParent())
    if host and Helpers.ApplyIconStyle then Helpers.ApplyIconStyle(host, icon, opts.skinName) end

    local existing = SkinBase.GetFrameData(icon, "iconBorder")
    if existing then
        if opts.border then SkinBase.SetBackdropColors(existing, opts.border, nil) end
        return existing
    end

    if not host then return end
    local pixels = opts.pixels or SkinBase.CHROME.BORDER_PX or 1
    local border = CreateFrame("Frame", nil, host, "BackdropTemplate")
    SkinBase.SetExpandedPixelPoints(border, icon, pixels)
    if border.SetFrameLevel and host.GetFrameLevel then
        border:SetFrameLevel(host:GetFrameLevel())
    end
    if border.EnableMouse then border:EnableMouse(false) end

    local bc = opts.border
    if not bc then
        local sr, sg, sb, sa = SkinBase.GetWindowColors()
        bc = { sr, sg, sb, sa }
    end
    SkinBase.ApplyPixelBackdrop(border, pixels, false, false, bc)
    SkinBase.SetFrameData(icon, "iconBorder", border)
    return border
end

function SkinBase.RoundIconTexture(owner, texture)
    if not owner or not texture or not texture.AddMaskTexture then return end
    local mask = SkinBase.GetFrameData(texture, "roundedIconMask")
    if not mask then
        mask = owner:CreateMaskTexture()
        mask:SetTexture(Helpers.AssetPath .. "appearance\\RoundedIconMask.tga", "CLAMPTOBLACKADDITIVE", "CLAMPTOBLACKADDITIVE")
        mask:SetAllPoints(texture)
        texture:AddMaskTexture(mask)
        SkinBase.SetFrameData(texture, "roundedIconMask", mask)
    end
end

function SkinBase.RoundBarTexture(owner, texture)
    if not owner or not texture or not texture.AddMaskTexture then return end
    local mask = SkinBase.GetFrameData(owner, "roundedBarMask")
    if not mask then
        mask = owner:CreateMaskTexture()
        mask:SetTexture(Helpers.AssetPath .. "appearance\\RoundedBarMask.tga", "CLAMPTOBLACKADDITIVE", "CLAMPTOBLACKADDITIVE")
        mask:SetAllPoints(owner)
        SkinBase.SetFrameData(owner, "roundedBarMask", mask)
    end
    local attached = SkinBase.GetFrameData(texture, "roundedBarMaskAttachments")
    if not attached then
        attached = {}
        SkinBase.SetFrameData(texture, "roundedBarMaskAttachments", attached)
    end
    if not attached[mask] then
        texture:AddMaskTexture(mask)
        attached[mask] = true
    end
end

function SkinBase.SkinStatusBar(bar, opts)
    if not bar or SkinBase.IsStyled(bar) then return end
    opts = opts or {}

    if bar.SetStatusBarTexture then
        if Helpers.ApplyBarStyle then
            Helpers.ApplyBarStyle(bar, opts.texture or DEFAULT_BACKDROP_TEXTURE)
        else
            bar:SetStatusBarTexture(opts.texture or DEFAULT_BACKDROP_TEXTURE)
        end
        UIKit.DisablePixelSnap(bar)
        SkinBase.RoundBarTexture(bar, bar.GetStatusBarTexture and bar:GetStatusBarTexture())
    end
    if bar.SetStatusBarColor then
        local r, g, b, a
        if opts.color then
            r, g, b, a = opts.color[1], opts.color[2], opts.color[3], opts.color[4]
        else
            r, g, b, a = SkinBase.GetSkinBarColor(opts.settings, opts.prefix)
        end
        bar:SetStatusBarColor(r or 0.5, g or 0.5, b or 0.5, a or 1)
    end
    if opts.backdrop ~= false then
        local sr, sg, sb, sa, bgr, bgg, bgb, bga = SkinBase.GetWindowColors()
        SkinBase.CreateBackdrop(bar, sr, sg, sb, sa, bgr, bgg, bgb, bga, opts.radius or 6)
    end
    SkinBase.MarkStyled(bar)
end

function SkinBase.SkinNextPrevButton(button, direction, opts)
    if not button or SkinBase.GetFrameData(button, "nextPrevStyled") then return end
    opts = opts or {}

    SkinBase.SkinButton(button, { strip = true })

    local bd = SkinBase.GetBackdrop(button)
    if bd and SkinBase.SetInsetPixelPoints then
        SkinBase.SetInsetPixelPoints(bd, button, opts.inset or 4)
    end

    if button.CreateFontString then
        local glyph = button:CreateFontString(nil, "OVERLAY")
        local font = (Helpers.GetGeneralFont and Helpers.GetGeneralFont()) or STANDARD_TEXT_FONT
        glyph:SetFont(font, opts.size or 14, "OUTLINE")
        local isPrev = direction == "left" or direction == "prev"
        glyph:SetText(("|A:%s:%d:%d|a"):format(
            isPrev and "common-icon-backarrow" or "common-icon-forwardarrow", opts.size or 14, opts.size or 14))
        glyph:SetPoint("CENTER")
        glyph:SetTextColor(1, 1, 1, 1)
        SkinBase.SetFrameData(button, "nextPrevGlyph", glyph)
    end
    SkinBase.SetFrameData(button, "nextPrevStyled", true)
end

function SkinBase.SkinCheckBox(check, opts)
    if not check or SkinBase.IsStyled(check) then return end
    opts = opts or {}

    local normal = check.GetNormalTexture and check:GetNormalTexture()
    if normal then
        if normal.SetTexture then normal:SetTexture(nil) end
        if normal.SetAlpha then normal:SetAlpha(0) end
    end
    local pushed = check.GetPushedTexture and check:GetPushedTexture()
    if pushed and pushed.SetAlpha then pushed:SetAlpha(0) end
    local hl = check.GetHighlightTexture and check:GetHighlightTexture()
    if hl and hl.SetAlpha then hl:SetAlpha(0) end

    local sr, sg, sb, sa, bgr, bgg, bgb, bga = SkinBase.GetWindowColors()
    SkinBase.CreateBackdrop(check, sr, sg, sb, sa, bgr, bgg, bgb, bga)

    local ar, ag, ab = UIKit.GetAccentColor()
    local checked = check.GetCheckedTexture and check:GetCheckedTexture()
    if checked then
        if checked.SetVertexColor and ar then checked:SetVertexColor(ar, ag, ab, 1) end
        if checked.SetDrawLayer then checked:SetDrawLayer("OVERLAY", 7) end
    end
    local disabledChecked = check.GetDisabledCheckedTexture and check:GetDisabledCheckedTexture()
    if disabledChecked then
        if disabledChecked.SetVertexColor and ar then
            disabledChecked:SetVertexColor(ar * 0.5, ag * 0.5, ab * 0.5, 1)
        end
        if disabledChecked.SetDrawLayer then disabledChecked:SetDrawLayer("OVERLAY", 7) end
    end

    SkinBase.MarkStyled(check)
end

function SkinBase.HandleIconBorder(nativeBorder, quiBorder, opts)
    if not nativeBorder or not quiBorder then return end
    if SkinBase.GetFrameData(nativeBorder, "iconBorderHandled") then return end
    SkinBase.SetFrameData(nativeBorder, "iconBorderHandled", true)
    opts = opts or {}
    local default = opts.defaultBorder

    if nativeBorder.SetVertexColor then
        hooksecurefunc(nativeBorder, "SetVertexColor", function(_, r, g, b, a)
            SkinBase.SetBackdropColors(quiBorder, { r, g, b, a or 1 }, nil)
        end)
    end
    if default then
        local function revert() SkinBase.SetBackdropColors(quiBorder, default, nil) end
        if nativeBorder.Hide then hooksecurefunc(nativeBorder, "Hide", revert) end
        if nativeBorder.SetShown then
            hooksecurefunc(nativeBorder, "SetShown", function(_, shown)
                if shown == false then revert() end
            end)
        end
    end

    if nativeBorder.GetVertexColor then
        local ok, r, g, b, a = pcall(nativeBorder.GetVertexColor, nativeBorder)
        if ok and r then SkinBase.SetBackdropColors(quiBorder, { r, g, b, a or 1 }, nil) end
    end

    if nativeBorder.SetAlpha then nativeBorder:SetAlpha(0) end
end

function SkinBase.SkinTrimScrollBar(scrollBar, opts)
    if not scrollBar then return end
    opts = opts or {}

    local track = scrollBar.Track
    local nativeThumb = track and track.Thumb
    if track then
        track:SetAlpha(nativeThumb and 1 or 0)
        if nativeThumb then
            for _, key in ipairs({ "Begin", "Middle", "End" }) do
                SkinBase.ClampTextureHidden(track[key], true)
                SkinBase.ClampTextureHidden(nativeThumb[key], true)
            end
            local role = QUI and QUI.GUI and QUI.GUI.Colors and QUI.GUI.Colors.scrollThumb
            local color = opts.color or role or { 1, 1, 1, 0.6 }
            SkinBase.CreateBackdrop(nativeThumb, nil, nil, nil, nil, nil, nil, nil, nil, 4)
            local bd = SkinBase.GetBackdrop(nativeThumb)
            local thumbColor = { color[1], color[2], color[3], opts.alpha or color[4] or 0.6 }
            SkinBase.SetBackdropColors(bd, thumbColor, thumbColor)
        end
    end
    if scrollBar.Background then scrollBar.Background:SetAlpha(0) end

    local thumb = scrollBar.ThumbTexture or (scrollBar.GetThumbTexture and scrollBar:GetThumbTexture()) or scrollBar.Thumb
    if thumb then
        -- Thumb colour is the shared scrollThumb role (accent @ .6), never the
        -- skin bar/border colour (invisible with dark or hidden borders).
        local r, g, b, a
        if opts.color then
            r, g, b, a = opts.color[1], opts.color[2], opts.color[3], opts.color[4]
        else
            local gui = QUI and QUI.GUI
            local role = gui and gui.Colors and gui.Colors.scrollThumb
            if role then
                r, g, b, a = role[1], role[2], role[3], role[4]
            else
                r, g, b, a = 1, 1, 1, 0.27
            end
        end
        thumb:SetColorTexture(r or 1, g or 1, b or 1, opts.alpha or a or 0.6)
        UIKit.DisablePixelSnap(thumb)
        thumb:SetWidth((opts.width or 8) * SkinBase.GetPixelSize(scrollBar, 1))
    end

    local upBtn = scrollBar.ScrollUpButton or scrollBar.Back
    local downBtn = scrollBar.ScrollDownButton or scrollBar.Forward
    if upBtn then upBtn:SetAlpha(0); upBtn:SetSize(1, 1) end
    if downBtn then downBtn:SetAlpha(0); downBtn:SetSize(1, 1) end
end

-- Category selection resolver. SelectedTexture visibility alone missed
-- lists that track selection on the button (isSelected / selected /
-- IsSelected()), on the owning list (selectedID / GetSelected()), or that
-- only the caller can decide (opts.isSelected callback).
local function CategoryButtonID(button)
    if button.categoryID ~= nil then return button.categoryID end
    if button.id ~= nil then return button.id end
    if button.GetID then return button:GetID() end
    return nil
end

local function IsCategorySelected(button)
    local probe = SkinBase.GetFrameData(button, "categoryIsSelected")
    if type(probe) == "function" then
        local result = probe(button)
        if result ~= nil then return result and true or false end
    end
    if type(button.IsSelected) == "function" and button:IsSelected() then return true end
    if button.isSelected or button.selected then return true end
    if button.SelectedTexture and button.SelectedTexture.IsShown and button.SelectedTexture:IsShown() then
        return true
    end
    local owner = SkinBase.GetFrameData(button, "categoryOwner")
        or (button.GetParent and button:GetParent())
    if type(owner) == "table" then
        if type(owner.GetSelected) == "function" then
            local sel = owner:GetSelected()
            if sel ~= nil then
                if sel == button then return true end
                local id = CategoryButtonID(button)
                if id ~= nil and sel == id then return true end
            end
        end
        if owner.selectedID ~= nil then
            local id = CategoryButtonID(button)
            if id ~= nil and owner.selectedID == id then return true end
        end
    end
    return false
end

function SkinBase.RefreshCategorySelected(button)
    local bd = SkinBase.GetBackdrop(button)
    local sc = SkinBase.GetFrameData(button, "skinColor")
    if not bd or not sc then return end
    local selected = IsCategorySelected(button)
    local label = button.Label or GetLabelFontString(button)
    local data = pixelBackdropData[bd]
    if data then data.borderColor, data.bgColor = nil, nil end
    local r, g, b, a = SkinBase.GetDepthColor("ROW")
    if selected then
        local vr, vg, vb = SkinVariantRGB(SkinBase.GetFrameData(button, "categoryVariant"), sc)
        bd:SetBackdropBorderColor(vr or sc[1], vg or sc[2], vb or sc[3], sc[4])
        bd:SetBackdropColor(r, g, b, a)
        -- Border colour is not a text colour: luminance-floored accent.
        local selectedText = SkinBase.GetFrameData(button, "categorySelectedTextColor")
        if not selectedText then
            local tr, tg, tb, ta = SkinBase.GetSkinTextAccent()
            selectedText = { tr, tg, tb, ta }
        end
        SetFontStringColor(label, selectedText)
    else
        local wc = SkinBase.GetFrameData(button, "windowColor") or sc
        bd:SetBackdropBorderColor(wc[1], wc[2], wc[3], (wc[4] or 1) * 0.5)
        bd:SetBackdropColor(r, g, b, 0.7)
        SetFontStringColor(label, SkinBase.GetFrameData(button, "categoryTextColor") or { 1, 1, 1, 1 })
    end
end

function SkinBase.SkinCategoryButton(button, opts)
    if not button or SkinBase.IsStyled(button) then return end
    opts = opts or {}
    SkinBase.StripTextures(button)
    if button.SelectedTexture then button.SelectedTexture:SetAlpha(0) end
    if button.NormalTexture then button.NormalTexture:SetAlpha(0) end
    local hl = button.GetHighlightTexture and button:GetHighlightTexture()
    if hl then hl:SetAlpha(0) end
    local sr, sg, sb, sa = SkinBase.GetSkinColors()
    local wr, wg, wb, wa = SkinBase.GetWindowColors()
    SkinBase.CreateBackdrop(button, wr, wg, wb, wa, nil, nil, nil, nil, opts.radius or 5)
    SkinBase.SetFrameData(button, "windowColor", { wr, wg, wb, wa })
    SkinBase.SetFrameData(button, "skinColor", { sr, sg, sb, sa })
    SkinBase.SetFrameData(button, "skinKind", "category")
    SkinBase.SetFrameData(button, "categorySelectedTextColor", opts.selectedTextColor)
    SkinBase.SetFrameData(button, "categoryTextColor", opts.textColor)
    SkinBase.SetFrameData(button, "categoryIsSelected", opts.isSelected)
    SkinBase.SetFrameData(button, "categoryOwner", opts.owner)
    SkinBase.SetFrameData(button, "categoryVariant", opts.variant)
    if opts.font ~= false then
        SkinBase.ApplyButtonFontObjects(button, { disabledColor = opts.disabledTextColor or DisabledTextColor() })
    end
    SkinBase.RefreshCategorySelected(button)
    SkinBase.HookHover(button, CategoryHover)
    SkinBase.MarkStyled(button)
end

function SkinBase.SkinDropdown(dropdown, opts)
    if not dropdown or SkinBase.IsStyled(dropdown) then return end
    opts = opts or {}
    local ar, ag, ab, aa = SkinBase.GetSkinColors()
    local sr, sg, sb, sa, bgr, bgg, bgb = SkinBase.GetWindowColors()
    local boost = opts.bgBoost or BG_BOOST_BUTTON

    if opts.noStrip then
    elseif opts.skinArrow then
        SkinBase.StripTextures(dropdown)
        SuppressButtonArt(dropdown)
        SkinBase.ClampTextureHidden(dropdown.Arrow)
    elseif opts.keepArrow then
        if dropdown.NineSlice then dropdown.NineSlice:SetAlpha(0) end
        if dropdown.NormalTexture then dropdown.NormalTexture:SetAlpha(0) end
        if dropdown.HighlightTexture then dropdown.HighlightTexture:SetAlpha(0) end
        if dropdown.Background then dropdown.Background:SetAlpha(0) end
    else
        SkinBase.StripTextures(dropdown)
    end

    SkinBase.CreateBackdrop(dropdown, sr, sg, sb, sa,
        math.min(bgr + boost, 1), math.min(bgg + boost, 1), math.min(bgb + boost, 1), 1, opts.radius or 5)
    local bd = SkinBase.GetBackdrop(dropdown)
    if bd then
        if opts.insetY then
            bd:ClearAllPoints()
            bd:SetPoint("TOPLEFT", 0, -opts.insetY)
            bd:SetPoint("BOTTOMRIGHT", 0, opts.insetY)
        end
        if opts.belowChildren then
            bd:SetFrameLevel(math.max(0, dropdown:GetFrameLevel() - 1))
        end
    end
    SkinBase.SetFrameData(dropdown, "windowColor", { sr, sg, sb, sa })
    SkinBase.SetFrameData(dropdown, "skinColor", { ar, ag, ab, aa })
    SkinBase.SetFrameData(dropdown, "bgColor", { bgr, bgg, bgb })
    SkinBase.SetFrameData(dropdown, "skinKind", "dropdown")
    SkinBase.SetFrameData(dropdown, "bgBoost", boost)
    if opts.skinArrow and not SkinBase.GetFrameData(dropdown, "dropdownCaret") then
        local arrow = dropdown.Arrow
        local caret = UIKit.CreateChevronCaret(dropdown, {
            point = arrow and "CENTER" or "RIGHT",
            relativeTo = arrow or dropdown,
            relativePoint = arrow and "CENTER" or "RIGHT",
            xPixels = arrow and 0 or -8,
            sizePixels = 10,
            lineWidthPixels = 6,
            expanded = true,
            a = 0.8,
        })
        SkinBase.SetFrameData(dropdown, "dropdownCaret", caret)
    end
    SkinBase.LockDropdownText(dropdown, 2)
    if opts.hover ~= false then AttachHover(dropdown) end
    SkinBase.MarkStyled(dropdown)
end

function SkinBase.SkinListContainer(list, rowStyler)
    if not list or SkinBase.IsStyled(list) then return end
    if list.NineSlice then list.NineSlice:Hide() end
    if list.BackgroundNineSlice then list.BackgroundNineSlice:Hide() end
    if list.Background and list.Background.SetAlpha then list.Background:SetAlpha(0) end
    SkinBase.StripTextures(list)
    if list.ScrollBox and rowStyler then
        SkinBase.HookScrollBoxAcquired(list.ScrollBox, rowStyler)
    end
    if list.ScrollBar then
        SkinBase.SkinTrimScrollBar(list.ScrollBar)
    end
    if list.ResultsText then
        SkinBase.SkinFontString(list.ResultsText, { fontOnly = true })
        SkinBase.LockFontObject(list.ResultsText, { fontOnly = true })
    end
    SkinBase.MarkStyled(list)
end

function SkinBase.RefreshWidget(frame)
    if not frame then return end
    local bd = SkinBase.GetBackdrop(frame)
    if not bd then return end
    local kind = SkinBase.GetFrameData(frame, "skinKind")
    if not kind then return end
    local ar, ag, ab, aa = SkinBase.GetSkinColors()
    local sr, sg, sb, sa, bgr, bgg, bgb, bga = SkinBase.GetWindowColors()

    if kind == "button" or kind == "dropdown" then
        local boost = SkinBase.GetFrameData(frame, "bgBoost") or BG_BOOST_BUTTON
        SkinBase.SetBackdropColors(bd,
            { sr, sg, sb, sa },
            { math.min(bgr + boost, 1), math.min(bgg + boost, 1), math.min(bgb + boost, 1), 1 })
        SkinBase.SetFrameData(frame, "windowColor", { sr, sg, sb, sa })
        SkinBase.SetFrameData(frame, "skinColor", { ar, ag, ab, aa })
        if kind == "dropdown" then
            SkinBase.SetFrameData(frame, "bgColor", { bgr, bgg, bgb })
        else
            ApplyButtonVariantBorder(frame)
        end
    elseif kind == "editbox" then
        SkinBase.SetBackdropColors(bd, { sr, sg, sb, sa }, { bgr, bgg, bgb, bga })
        SkinBase.SetFrameData(frame, "skinColor", { sr, sg, sb, sa })
    elseif kind == "row" then
        local boost = SkinBase.GetFrameData(frame, "bgBoost") or BG_BOOST_ROW
        local bgAlpha = SkinBase.GetFrameData(frame, "bgAlpha") or 0.6
        local mult = SkinBase.GetFrameData(frame, "borderAlphaMult") or 0.5
        SkinBase.SetBackdropColors(bd,
            { sr, sg, sb, sa * mult },
            { math.min(bgr + boost, 1), math.min(bgg + boost, 1), math.min(bgb + boost, 1), bgAlpha })
        SkinBase.SetFrameData(frame, "windowColor", { sr, sg, sb, sa * mult })
        SkinBase.SetFrameData(frame, "skinColor", { ar, ag, ab, aa * mult })
    elseif kind == "category" then
        SkinBase.SetFrameData(frame, "windowColor", { sr, sg, sb, sa })
        SkinBase.SetFrameData(frame, "skinColor", { ar, ag, ab, aa })
        SkinBase.RefreshCategorySelected(frame)
    end

    if SkinBase.GetFrameData(frame, "qHover") then HoverEnter(frame) end
    if SkinBase.GetFrameData(frame, "skinFont") then
        local color = SkinBase.GetFrameData(frame, "skinFontColor")
        if kind == "editbox" then
            SkinBase.SkinFontString(frame, { color = color })
        else
            local disabledColor = SkinBase.GetFrameData(frame, "skinFontDisabledColor") or DisabledTextColor()
            SkinBase.ApplyButtonFontObjects(frame, { color = color, disabledColor = disabledColor })
        end
    end
end

function SkinBase.SkinButtonFrameTemplate(frame)
    if not frame then return end
    SkinBase.HidePortraitFrameChrome(frame)
    local sr, sg, sb, sa, bgr, bgg, bgb, bga = SkinBase.GetWindowColors()
    SkinBase.CreateBackdrop(frame, sr, sg, sb, sa, bgr, bgg, bgb, bga, 8)
    if frame.CloseButton then
        SkinBase.SkinCloseButton(frame.CloseButton)
    end
end

function SkinBase.SkinWindow(frame, opts)
    if not frame then return end
    opts = opts or {}
    local depth = opts.depth or 4

    SkinBase.HidePortraitFrameChrome(frame)
    if not opts.noBackdrop then
        local sr, sg, sb, sa, bgr, bgg, bgb, bga = SkinBase.GetWindowColors()
        SkinBase.CreateBackdrop(frame, sr, sg, sb, sa, bgr, bgg, bgb, bga, opts.radius or 8)
    end
    if not opts.noClose and frame.CloseButton then
        SkinBase.SkinCloseButton(frame.CloseButton)
    end
    if opts.tabs then
        SkinBase.SkinTabGroup(opts.tabs, opts.tabOwner or frame, { resizeToText = true })
    end

    if not opts.noButtonFonts then
        SkinBase.ApplyButtonFontObjectsDeep(frame, depth)
    end

    if opts.scrollBars then
        for _, bar in ipairs(opts.scrollBars) do
            SkinBase.SkinTrimScrollBar(bar)
        end
    end
end

ns.SkinBase = UIKit
