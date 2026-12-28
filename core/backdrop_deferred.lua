local ADDON_NAME, ns = ...
local Helpers = ns.Helpers

local QUICore = ns.Addon

local _pendingBackdropData = Helpers.CreateStateTable()

local function _CheckFrameHasValidSize(frame)
    local w = frame:GetWidth()
    local h = frame:GetHeight()
    if w and h then
        local test = w + h
        return test > 0
    end
    return false
end

local BACKDROP_MAX_RETRIES = 50

-- The latest request wins, also when it clears the backdrop.
local function RememberPendingBackdrop(frame, backdropInfo, borderColor, bgColor)
    local data = _pendingBackdropData[frame]
    if not data then
        data = {}
        _pendingBackdropData[frame] = data
    end
    data.info, data.borderColor, data.bgColor, data.retries = backdropInfo, borderColor, bgColor, 0
    QUICore.__pendingBackdrops = QUICore.__pendingBackdrops or {}
    QUICore.__pendingBackdrops[frame] = true
end

local function ForgetPendingBackdrop(frame)
    local pending = QUICore.__pendingBackdrops
    if not pending or not pending[frame] then return end
    _pendingBackdropData[frame] = nil
    pending[frame] = nil
    if next(pending) == nil then ns.CombatQueue.Cancel("QUICore.Backdrops") end
end

local function ApplyPendingBackdrops()
    local stillPending = false
    for frame in pairs(QUICore.__pendingBackdrops) do
        local data = _pendingBackdropData[frame]
        if not data then
            ForgetPendingBackdrop(frame)
        elseif ns.SafeCallMethod("defer-ooc", frame, "SetBackdrop", data.info) then
            if data.info and data.borderColor then
                local c = data.borderColor
                frame:SetBackdropBorderColor(c[1], c[2], c[3], c[4] or 1)
            end
            if data.info and data.bgColor then
                local c = data.bgColor
                frame:SetBackdropColor(c[1], c[2], c[3], c[4] or 1)
            end
            ForgetPendingBackdrop(frame)
        else
            stillPending = true
        end
    end
    if stillPending then
        ns.CombatQueue.Enqueue("QUICore.Backdrops", ApplyPendingBackdrops, "deferred", true)
    end
end

function QUICore.SafeSetBackdrop(frame, backdropInfo, borderColor, bgColor)
    if not frame or not frame.SetBackdrop then return false end

    local hasValidSize = false
    local ok, result = ns.SafeCall("defer-ooc", _CheckFrameHasValidSize, frame)
    if ok and result then
        hasValidSize = true
    end

    if not hasValidSize then
        RememberPendingBackdrop(frame, backdropInfo, borderColor, bgColor)

        if not QUICore.__backdropUpdateFrame then
            local updateFrame = CreateFrame("Frame")
            local elapsed = 0
            updateFrame:SetScript("OnUpdate", function(self, delta)
                elapsed = elapsed + delta
                if elapsed < 0.1 then return end
                elapsed = 0
                if InCombatLockdown() then return end

                local processed = QUICore.__backdropProcessed
                if not processed then
                    processed = {}
                    QUICore.__backdropProcessed = processed
                end
                wipe(processed)
                local totalCount = 0
                for pendingFrame in pairs(QUICore.__pendingBackdrops or {}) do
                    totalCount = totalCount + 1
                    local pendingData = _pendingBackdropData[pendingFrame]
                    if pendingFrame and pendingData then
                        pendingData.retries = (pendingData.retries or 0) + 1
                        if pendingData.retries > BACKDROP_MAX_RETRIES then
                            _pendingBackdropData[pendingFrame] = nil
                            processed[#processed + 1] = pendingFrame
                        else
                            local checkOk, checkResult = ns.SafeCall("defer-ooc", _CheckFrameHasValidSize, pendingFrame)

                            if checkOk and checkResult and not InCombatLockdown() then
                                local setOk = ns.SafeCallMethod("defer-ooc", pendingFrame, "SetBackdrop", pendingData.info)
                                if setOk then
                                    if pendingData.info and pendingData.borderColor then
                                        local c = pendingData.borderColor
                                        pendingFrame:SetBackdropBorderColor(c[1], c[2], c[3], c[4] or 1)
                                    end
                                    if pendingData.info and pendingData.bgColor then
                                        local c = pendingData.bgColor
                                        pendingFrame:SetBackdropColor(c[1], c[2], c[3], c[4] or 1)
                                    end
                                    _pendingBackdropData[pendingFrame] = nil
                                    processed[#processed + 1] = pendingFrame
                                end
                            end
                        end
                    else
                        processed[#processed + 1] = pendingFrame
                    end
                end

                for _, pf in ipairs(processed) do
                    ForgetPendingBackdrop(pf)
                end

                if #processed >= totalCount then
                    self:SetScript("OnUpdate", nil)
                    self:Hide()
                end
            end)
            QUICore.__backdropUpdateHandler = updateFrame:GetScript("OnUpdate")
            QUICore.__backdropUpdateFrame = updateFrame
        end
        if QUICore.__backdropUpdateHandler then
            QUICore.__backdropUpdateFrame:SetScript("OnUpdate", QUICore.__backdropUpdateHandler)
        end
        QUICore.__backdropUpdateFrame:Show()
        return false
    end

    if InCombatLockdown() then
        RememberPendingBackdrop(frame, backdropInfo, borderColor, bgColor)
        ns.CombatQueue.Enqueue("QUICore.Backdrops", ApplyPendingBackdrops, "deferred")
        return false
    end

    local setOk = ns.SafeCallMethod("defer-ooc", frame, "SetBackdrop", backdropInfo)
    -- This write is newer than whatever still waits for the combat-end tick.
    if setOk then ForgetPendingBackdrop(frame) end
    if setOk and backdropInfo then
        if borderColor then
            frame:SetBackdropBorderColor(borderColor[1], borderColor[2], borderColor[3], borderColor[4] or 1)
        end
        if bgColor then
            frame:SetBackdropColor(bgColor[1], bgColor[2], bgColor[3], bgColor[4] or 1)
        end
    end
    return setOk
end
