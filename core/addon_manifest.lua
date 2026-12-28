-- Gameplay-addon LoD audit (Perf #03 §4):
-- The four profile-flagged gameplay sibling addons remain class="login" rather
-- than LoadOnDemand because each has eager login/combat constraints that must
-- be refactored before any future LoD conversion:
--   - QUI_Chat: registers combat/button-bar events at load time
--     (QUI_Chat/chat/button_bar.lua:630-636) and owns Blizzard chat hooks.
--   - QUI_Nameplates: installs nameplate driver listeners and Blizzard hooks
--     eagerly (QUI_Nameplates/nameplates/driver.lua:746-786).
--   - QUI_UnitFrames: spawns secure unit frames without a top-level master
--     enabled gate at init (QUI_UnitFrames/unitframes/unitframes.lua:3497-3524).
--   - QUI_GroupFrames: guards expensive work at groupframes.lua:5837, but
--     secure group headers and login roster events require pre-combat setup.
local MANIFEST = {
    { folder = "QUI_ActionBars",   class = "login",                                                  sources = { "modules/actionbars" } },
    { folder = "QUI_CDM",          class = "login",                                                  sources = { "modules/cdm" } },
    { folder = "QUI_Chat",         class = "login", legacyFlag = { "chat", "enabled" },              sources = { "modules/chat" } },
    { folder = "QUI_GroupFrames",  class = "login", legacyFlag = { "quiGroupFrames", "enabled" },    sources = { "modules/groupframes" } },
    { folder = "QUI_Nameplates",   class = "login", legacyFlag = { "nameplates", "enabled" },        sources = {} },
    { folder = "QUI_ResourceBars", class = "login",                                                  sources = { "modules/resourcebars" } },
    { folder = "QUI_UnitFrames",   class = "login", legacyFlag = { "quiUnitFrames", "enabled" },   sources = { "modules/unitframes" } },
    { coreModule = "minimap",   flag = { "minimap",      "enabled" } },
    { coreModule = "infobar",   flag = { "infobar",      "enabled" } },
    { coreModule = "alts",      flag = { "alts",         "enabled" } },
    { coreModule = "datatexts", flag = { "quiDatatexts", "enabled" } },
    { coreModule = "skinning",  flag = { "skinning",     "enabled" } },
    { folder = "QUI_DamageMeter",  class = "lod", legacyFlag = { "damageMeter", "native", "enabled" }, loadPolicy = "profile", sources = { "modules/damage_meter" } },
    { folder = "QUI_Bags",         class = "lod", legacyFlag = { "bags", "enabled" }, defaultEnabled = false, loadPolicy = "profile", sources = { "modules/bags" } },
    { folder = "QUI_Reminders",    class = "lod", loadPolicy = "profile", profileFlags = { { "reminders", "enabled" }, { "spellReminders", "enabled" } }, sources = {} },
    { folder = "QUI_UnderlightAnglerHelper", class = "lod", loadPolicy = "context", sources = {} },
}

local ADDON_NAME, ns = ...
if type(ns) == "table" then
    ns.AddonManifest = MANIFEST
end
return MANIFEST
