local _, ns = ...

_G.QUI_OpenAltsRoster = function()
    local p = QUI and QUI.db and QUI.db.profile
    if p and p.alts and p.alts.enabled == false then return end
    if InCombatLockdown and InCombatLockdown() then
        print("|cff60A5FAQUI:|r " .. ((ns.L and ns.L["Unavailable during combat."]) or "Unavailable during combat."))
        return
    end
    if not (ns.Alts and ns.Alts.Window) then
        if QUI and type(QUI.EnsureOptionsLoaded) == "function" then
            local ok, reason = QUI:EnsureOptionsLoaded()
            if not ok then
                local fmt = (ns.L and ns.L["Options could not be loaded (%s)."]) or "Options could not be loaded (%s)."
                print("|cff60A5FAQUI:|r " .. fmt:format(tostring(reason)))
                return
            end
        end
    end
    if ns.Alts and ns.Alts.Window then ns.Alts.Window.Toggle() end
end
