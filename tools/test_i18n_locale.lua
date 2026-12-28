-- QUI i18n locale-runtime tests. Run: lua5.1 tools/test_i18n_locale.lua
--
-- The overlays are POSITIONAL and split into two buckets:
--   * core/locale/enUS.lua + core/locale/<loc>.lua          (runtime, QUI.toc)
--   * core/locale/options/enUS.lua + core/locale/options/<loc>.lua (QUI_Options.toc)
-- locale.lua flattens active translations directly into ns.L (zero __index
-- overhead on hits), releases intermediate arrays immediately, and exposes
-- ns.LocaleData.ApplyOverlay so deferred Options translations merge into the
-- exact same ns.L reference.
local failures = 0
local passed = 0
local function check(name, cond)
    if cond then
        passed = passed + 1
        print("ok   - " .. name)
    else
        failures = failures + 1
        print("FAIL - " .. name)
    end
end

-- Build a fake core namespace with locale data, then load locale.lua against it.
local function buildNS(activeArray, keyArray)
    local ns = { LocaleData = { keys = keyArray, active = activeArray } }
    local chunk = assert(loadfile("core/locale/locale.lua"))
    chunk("QUI", ns)            -- mimic WoW's (ADDON_NAME, ns) vararg
    return ns
end

local keys   = { "Active Profile", "Cancel", "Close" }
local active = { nil, "Abbrechen" }   -- partial translation, slot 1 held nil

local ns1 = buildNS(active, keys)
local L1 = ns1.L
check("active value wins",            L1["Cancel"] == "Abbrechen")
check("active value flattened direct", rawget(L1, "Cancel") == "Abbrechen")
check("held nil slot falls back",     L1["Active Profile"] == "Active Profile")
check("held nil slot not rawset",     rawget(L1, "Active Profile") == nil)
check("missing tail falls back",      L1["Close"] == "Close")
check("unknown key returns key",      L1["Not Extracted"] == "Not Extracted")
check("unknown key not rawset",       rawget(L1, "Not Extracted") == nil)
check("locale.lua frees keys array",  ns1.LocaleData.keys == nil)
check("locale.lua frees active array", ns1.LocaleData.active == nil)

local ns2 = buildNS(nil, keys)     -- enUS client: no active table
local L2 = ns2.L
check("enUS client returns key",      L2["Active Profile"] == "Active Profile")
check("enUS unknown returns key",     L2["Whatever"] == "Whatever")
check("enUS L stays empty table",     next(L2) == nil)
check("enUS frees keys array",        ns2.LocaleData.keys == nil)

-- Slot N must mean key N: a translation may not leak onto its neighbour.
local ns3 = buildNS({ "Aktives Profil", "Abbrechen", "Schliessen" }, keys)
local L3 = ns3.L
check("id 1 resolves to id 1",        L3["Active Profile"] == "Aktives Profil")
check("id 2 resolves to id 2",        L3["Cancel"] == "Abbrechen")
check("id 3 resolves to id 3",        L3["Close"] == "Schliessen")

-- ApplyOverlay mutates ns.L in-place so earlier `local L = ns.L` captures see
-- deferred Options translations without re-reading ns.L.
local capturedL = ns1.L
local applied = ns1.LocaleData.ApplyOverlay(
    { "Options One", "Options Two", "Options Three" },
    { "Optionen Eins", nil, "Optionen Drei" }
)
check("ApplyOverlay returns applied count", applied == 2)
check("ns.L reference identity preserved",  ns1.L == capturedL)
check("captured L sees overlaid key 1",     capturedL["Options One"] == "Optionen Eins")
check("overlaid key flattened direct",      rawget(capturedL, "Options One") == "Optionen Eins")
check("overlaid nil slot falls back",       capturedL["Options Two"] == "Options Two")
check("captured L sees overlaid key 3",     capturedL["Options Three"] == "Optionen Drei")
check("earlier runtime translation kept",   capturedL["Cancel"] == "Abbrechen")
check("ApplyOverlay handles nil inputs",    ns1.LocaleData.ApplyOverlay(nil, nil) == 0)

-- core/locale/options/apply.lua applies optionsKeys/optionsActive and frees them.
ns1.LocaleData.optionsKeys = { "Deferred Label", "Deferred Fallback" }
ns1.LocaleData.optionsActive = { "Verzoegertes Label", nil }
assert(loadfile("core/locale/options/apply.lua"))("QUI_Options", ns1)
check("apply.lua overlays into captured L", capturedL["Deferred Label"] == "Verzoegertes Label")
check("apply.lua preserves nil fallback",   capturedL["Deferred Fallback"] == "Deferred Fallback")
check("apply.lua frees optionsKeys",        ns1.LocaleData.optionsKeys == nil)
check("apply.lua frees optionsActive",      ns1.LocaleData.optionsActive == nil)

if failures > 0 then os.exit(1) end
print(("\n%d checks passed"):format(passed))
