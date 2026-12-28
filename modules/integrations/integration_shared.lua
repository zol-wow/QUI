local ADDON_NAME, ns = ...

local IntegrationShared = {}
ns.QUI_IntegrationShared = IntegrationShared

function IntegrationShared.GetAnchorFrame(anchorName)
    if not anchorName or anchorName == "disabled" then
        return nil
    end

    local QUICore = ns.Addon

    if anchorName == "essential" then
        return _G.QUI_GetCDMViewerFrame and _G.QUI_GetCDMViewerFrame("essential")
    elseif anchorName == "utility" then
        return _G.QUI_GetCDMViewerFrame and _G.QUI_GetCDMViewerFrame("utility")
    elseif anchorName == "primary" then
        return QUICore and QUICore.powerBar
    elseif anchorName == "secondary" then
        return QUICore and QUICore.secondaryPowerBar
    elseif anchorName == "playerCastbar" then
        return ns.QUI_Castbar and ns.QUI_Castbar.castbars and ns.QUI_Castbar.castbars["player"]
    elseif anchorName == "playerFrame" then
        return ns.QUI_UnitFrames and ns.QUI_UnitFrames.frames and ns.QUI_UnitFrames.frames.player
    elseif anchorName == "targetFrame" then
        return ns.QUI_UnitFrames and ns.QUI_UnitFrames.frames and ns.QUI_UnitFrames.frames.target
    end

    if ns.QUI_Anchoring and ns.QUI_Anchoring.GetAnchorTarget then
        return ns.QUI_Anchoring:GetAnchorTarget(anchorName)
    end

    return nil
end

function IntegrationShared.MakeQueueRetry(moduleName)
    local retryTimer
    return function()
        if retryTimer then
            return
        end
        retryTimer = C_Timer.NewTimer(1.0, function()
            retryTimer = nil
            local module = ns[moduleName]
            if module then
                module:ApplyAllPositions()
            end
        end)
    end
end

-- Reapplies the module's positions shortly after combat next ends.
function IntegrationShared.MakeCombatRetry(moduleName)
    local function Apply()
        ns[moduleName]:ApplyAllPositions()
    end
    local function ScheduleApply()
        C_Timer.After(0.1, Apply)
    end
    return function()
        ns.CombatQueue.Enqueue(moduleName, ScheduleApply, "immediate", true)
    end
end
