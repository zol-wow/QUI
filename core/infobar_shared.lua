local _, ns = ...

local Shared = ns.QUI_InfoBarShared or {}
ns.QUI_InfoBarShared = Shared

function Shared.EnsureWidgetSettings(db, widgetId)
    local createdContainer = false
    if not db.widgetSettings then
        db.widgetSettings = {}
        createdContainer = true
    end
    local createdEntry = false
    if not db.widgetSettings[widgetId] then
        db.widgetSettings[widgetId] = { shortLabel = false, noLabel = false,
            minWidth = 0, xOffset = 0, hideIcon = false, clickThrough = false }
        createdEntry = true
    end
    local ws = db.widgetSettings[widgetId]
    if createdContainer or createdEntry then
        local gui = _G.QUI and _G.QUI.GUI
        if gui and gui._dbPathIndex
            and type(gui.RegisterSearchDBTablePath) == "function"
            and type(gui.ResolveSearchDBTablePath) == "function"
        then
            local basePath = gui:ResolveSearchDBTablePath(db)
            if type(basePath) == "string" and basePath ~= "" then
                local wsRootPath = basePath .. ".widgetSettings"
                if createdContainer then
                    gui:RegisterSearchDBTablePath(db.widgetSettings, wsRootPath)
                end
                if createdEntry and type(widgetId) == "string" and widgetId ~= ""
                    and not widgetId:find(".", 1, true)
                then
                    gui:RegisterSearchDBTablePath(ws, wsRootPath .. "." .. widgetId)
                end
            end
        end
    end
    if ws.shortLabel == nil then ws.shortLabel = false end
    if ws.noLabel == nil then ws.noLabel = false end
    if ws.minWidth == nil then ws.minWidth = 0 end
    if ws.xOffset == nil then ws.xOffset = 0 end
    if ws.hideIcon == nil then ws.hideIcon = false end
    if ws.clickThrough == nil then ws.clickThrough = false end
    return ws
end
