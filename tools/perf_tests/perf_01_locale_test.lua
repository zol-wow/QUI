-- Regression & verification suite for Performance Optimization #01:
-- Locale Split (Runtime vs Options) & enUS Fast-Path.
-- Run: lua tools/perf_tests/perf_01_locale_test.lua

local LOCALES = {
    "deDE", "esES", "esMX", "frFR", "itIT",
    "koKR", "ptBR", "ruRU", "zhCN", "zhTW",
}

local failures = 0
local passed = 0
local function check(name, cond, detail)
    if cond then
        passed = passed + 1
    else
        failures = failures + 1
        io.stderr:write(("FAIL: %s%s\n"):format(name, detail and (" (" .. tostring(detail) .. ")") or ""))
    end
end

local function readAll(path)
    local fh = assert(io.open(path, "rb"), "missing file: " .. path)
    local text = fh:read("*a")
    fh:close()
    return (text:gsub("\r\n", "\n"))
end

local function checksumOf(path)
    local sum = readAll(path):match("\n%-%- keyset: (%x+)\n")
    assert(sum, path .. " missing '-- keyset: <hex>' line")
    return sum
end

local function loadRuntimeChain(ns)
    assert(loadfile("core/locale/enUS.lua"))("QUI", ns)
    for _, loc in ipairs(LOCALES) do
        assert(loadfile("core/locale/" .. loc .. ".lua"))("QUI", ns)
    end
    assert(loadfile("core/locale/locale.lua"))("QUI", ns)
end

local function loadOptionsChain(optNS)
    assert(loadfile("core/locale/options/enUS.lua"))("QUI_Options", optNS)
    for _, loc in ipairs(LOCALES) do
        assert(loadfile("core/locale/options/" .. loc .. ".lua"))("QUI_Options", optNS)
    end
    assert(loadfile("core/locale/options/apply.lua"))("QUI_Options", optNS)
end

local savedGetLocale = _G.GetLocale
local savedQUIDB = _G.QUIDB
local savedQUI = _G.QUI

local function restoreGlobals()
    _G.GetLocale = savedGetLocale
    _G.QUIDB = savedQUIDB
    _G.QUI = savedQUI
end

-- 1. enUS / enGB fast-path & override-to-English fast-path
for _, tc in ipairs({
    { name = "enUS default",          client = "enUS", selected = nil },
    { name = "enGB default",          client = "enGB", selected = nil },
    { name = "deDE override to enUS", client = "deDE", selected = "enUS" },
    { name = "deDE override to enGB", client = "deDE", selected = "enGB" },
}) do
    _G.GetLocale = function() return tc.client end
    _G.QUIDB = tc.selected and { global = { selectedLocale = tc.selected } } or nil
    local ns = {}
    loadRuntimeChain(ns)
    check(tc.name .. ": runtime keys nil",   ns.LocaleData.keys == nil)
    check(tc.name .. ": runtime active nil", ns.LocaleData.active == nil)
    check(tc.name .. ": ns.L empty table",   next(ns.L) == nil)
    check(tc.name .. ": passthrough lookup", ns.L["Any Key"] == "Any Key")

    local capturedL = ns.L
    loadOptionsChain(ns)
    check(tc.name .. ": optionsKeys nil",    ns.LocaleData.optionsKeys == nil)
    check(tc.name .. ": optionsActive nil",  ns.LocaleData.optionsActive == nil)
    check(tc.name .. ": ns.L stays empty",   next(ns.L) == nil)
    check(tc.name .. ": identity preserved", ns.L == capturedL)
    check(tc.name .. ": options passthrough", capturedL["Settings"] == "Settings")
end

-- 2. Load raw runtime + options key arrays and pick guaranteed translated keys
_G.GetLocale = function() return "deDE" end
_G.QUIDB = nil
local rawNS = {}
assert(loadfile("core/locale/enUS.lua"))("QUI", rawNS)
assert(loadfile("core/locale/deDE.lua"))("QUI", rawNS)
assert(loadfile("core/locale/options/enUS.lua"))("QUI_Options", rawNS)
assert(loadfile("core/locale/options/deDE.lua"))("QUI_Options", rawNS)

local rtKeys = rawNS.LocaleData.keys
local rtDe = rawNS.LocaleData.active
local optKeys = rawNS.LocaleData.optionsKeys
local optDe = rawNS.LocaleData.optionsActive

check("runtime enUS keys populated", type(rtKeys) == "table" and #rtKeys > 1000, #rtKeys)
check("options enUS keys populated", type(optKeys) == "table" and #optKeys > 4000, #optKeys)

-- Verify strict disjointness
local rtSet = {}
for i = 1, #rtKeys do
    check("runtime key unique #" .. i, not rtSet[rtKeys[i]])
    rtSet[rtKeys[i]] = true
end
local overlapCount = 0
for i = 1, #optKeys do
    if rtSet[optKeys[i]] then
        overlapCount = overlapCount + 1
    end
end
check("runtime and options keysets are strictly disjoint", overlapCount == 0, overlapCount)

-- Pick first translated key in runtime and first translated key in options where translation ~= English key
local sampleRtKey, sampleRtVal
for i = 1, #rtKeys do
    if rtDe[i] ~= nil and rtDe[i] ~= rtKeys[i] then
        sampleRtKey, sampleRtVal = rtKeys[i], rtDe[i]
        break
    end
end
local sampleOptKey, sampleOptVal
for i = 1, #optKeys do
    if optDe[i] ~= nil and optDe[i] ~= optKeys[i] then
        sampleOptKey, sampleOptVal = optKeys[i], optDe[i]
        break
    end
end
check("found translated runtime sample key", sampleRtKey ~= nil)
check("found translated options sample key", sampleOptKey ~= nil)

-- 3. Non-enUS login + selectedLocale override + QUI_Options bootstrap proxy overlay
for _, tc in ipairs({
    { name = "native deDE",           client = "deDE", selected = nil },
    { name = "enUS -> deDE override", client = "enUS", selected = "deDE" },
    { name = "frFR -> deDE override", client = "frFR", selected = "deDE" },
}) do
    _G.GetLocale = function() return tc.client end
    _G.QUIDB = tc.selected and { global = { selectedLocale = tc.selected } } or nil
    local ns = {}
    loadRuntimeChain(ns)
    assert(loadfile("core/ns_export_guard.lua"))("QUI", ns)

    -- Capture ns.L BEFORE QUI_Options loads (simulating file-scope `local L = ns.L`)
    local capturedL = ns.L
    check(tc.name .. ": runtime keys freed",         ns.LocaleData.keys == nil)
    check(tc.name .. ": runtime active freed",       ns.LocaleData.active == nil)
    check(tc.name .. ": runtime key resolves",       capturedL[sampleRtKey] == sampleRtVal)
    check(tc.name .. ": runtime key direct rawget",  rawget(capturedL, sampleRtKey) == sampleRtVal)
    check(tc.name .. ": options key English before LoD", capturedL[sampleOptKey] == sampleOptKey)
    check(tc.name .. ": options key absent before LoD",  rawget(capturedL, sampleOptKey) == nil)

    -- Simulate QUI_Options LoadOnDemand bootstrap proxy
    _G.QUI = { _ns = ns }
    local optNS = {}
    assert(loadfile("QUI_Options/bootstrap.lua"))("QUI_Options", optNS)
    loadOptionsChain(optNS)

    check(tc.name .. ": ns.L identity preserved",    ns.L == capturedL and optNS.L == capturedL)
    check(tc.name .. ": captured L sees options key", capturedL[sampleOptKey] == sampleOptVal)
    check(tc.name .. ": options key direct rawget",  rawget(capturedL, sampleOptKey) == sampleOptVal)
    check(tc.name .. ": runtime key still works",    capturedL[sampleRtKey] == sampleRtVal)
    check(tc.name .. ": optionsKeys freed",          ns.LocaleData.optionsKeys == nil)
    check(tc.name .. ": optionsActive freed",        ns.LocaleData.optionsActive == nil)
    check(tc.name .. ": zero ns export collisions",  #ns._NsExportCollisionLog == 0, #ns._NsExportCollisionLog)
end

-- 4. Checksum parity + search_cache resolution across ALL 10 non-enUS locales
local rtChecksum = checksumOf("core/locale/enUS.lua")
local optChecksum = checksumOf("core/locale/options/enUS.lua")

local loadSearchCache = dofile("tests/helpers/search_cache.lua")
local cache = loadSearchCache()
local scStrings, scCount = {}, 0
local function collectSC(v)
    if type(v) == "string" and v ~= "" and not scStrings[v] then
        scStrings[v] = true
        scCount = scCount + 1
    end
end
for _, list in ipairs({ cache.navigation or {}, cache.settings or {} }) do
    for _, entry in ipairs(list) do
        collectSC(entry.label)
        collectSC(entry.description)
        collectSC(entry.tabName)
        collectSC(entry.subTabName)
        collectSC(entry.sectionName)
        if type(entry.keywords) == "table" then
            for _, kw in ipairs(entry.keywords) do collectSC(kw) end
        end
    end
end

-- Also collect navigation catalog strings (section labels/ids, nested tab labels, contextLabel)
local navCatalogNS = {}
assert(loadfile("QUI_Options/search_cache.lua"))("QUI_Options", navCatalogNS)
local function collectCatalogSections(sections)
    if type(sections) ~= "table" then return end
    for _, sec in ipairs(sections) do
        if type(sec) == "table" then
            collectSC(sec.label)
            collectSC(sec.id)
            if type(sec.contexts) == "table" then
                for _, ctx in ipairs(sec.contexts) do
                    if type(ctx) == "table" then
                        collectSC(ctx.contextLabel)
                    end
                end
            end
        end
    end
end
if type(navCatalogNS.QUI_OptionsNavigationCatalog) == "table" then
    for _, page in pairs(navCatalogNS.QUI_OptionsNavigationCatalog) do
        if type(page) == "table" then
            collectCatalogSections(page.sections)
            if type(page.tabs) == "table" then
                for _, tab in ipairs(page.tabs) do
                    if type(tab) == "table" then
                        collectSC(tab.label)
                        collectCatalogSections(tab.sections)
                    end
                end
            end
        end
    end
end
check("navigation catalog strings included (Tooltip Visibility)", scStrings["Tooltip Visibility"] == true)

for _, loc in ipairs(LOCALES) do
    check(loc .. ": runtime keyset checksum matches",
        checksumOf("core/locale/" .. loc .. ".lua") == rtChecksum)
    check(loc .. ": options keyset checksum matches",
        checksumOf("core/locale/options/" .. loc .. ".lua") == optChecksum)

    _G.GetLocale = function() return loc end
    _G.QUIDB = nil

    -- Build authoritative expected map directly from both raw overlay buckets.
    local rawCheckNS = {}
    assert(loadfile("core/locale/enUS.lua"))("QUI", rawCheckNS)
    assert(loadfile("core/locale/" .. loc .. ".lua"))("QUI", rawCheckNS)
    assert(loadfile("core/locale/options/enUS.lua"))("QUI_Options", rawCheckNS)
    assert(loadfile("core/locale/options/" .. loc .. ".lua"))("QUI_Options", rawCheckNS)
    local expectedMap = {}
    for i = 1, #rawCheckNS.LocaleData.keys do
        local v = rawCheckNS.LocaleData.active[i]
        if v ~= nil then expectedMap[rawCheckNS.LocaleData.keys[i]] = v end
    end
    for i = 1, #rawCheckNS.LocaleData.optionsKeys do
        local v = rawCheckNS.LocaleData.optionsActive[i]
        if v ~= nil then expectedMap[rawCheckNS.LocaleData.optionsKeys[i]] = v end
    end

    local ns = {}
    loadRuntimeChain(ns)
    loadOptionsChain(ns)

    local hits = 0
    local mismatches = 0
    local firstMismatch = nil
    for text in pairs(scStrings) do
        local want = expectedMap[text]
        local got = ns.L[text]
        if want ~= nil then
            hits = hits + 1
            if got ~= want or rawget(ns.L, text) ~= want then
                mismatches = mismatches + 1
                if not firstMismatch then
                    firstMismatch = string.format("%q: got=%q want=%q", text, tostring(got), tostring(want))
                end
            end
        else
            if got ~= text or rawget(ns.L, text) ~= nil then
                mismatches = mismatches + 1
                if not firstMismatch then
                    firstMismatch = string.format("%q: expected English fallback, got=%q", text, tostring(got))
                end
            end
        end
    end
    local rate = scCount > 0 and (hits / scCount) or 0
    check(loc .. ": search_cache exact per-key resolution (0 mismatches)",
        mismatches == 0, firstMismatch)
    check(loc .. ": search_cache hit rate >= 60%", rate >= 0.60,
        string.format("%.1f%% (%d/%d)", rate * 100, hits, scCount))
end

-- 5. TOC ordering invariants (strip comment lines so prose mentions don't match)
local function stripTocComments(text)
    local out = {}
    for line in (text .. "\n"):gmatch("(.-)\n") do
        if not line:match("^%s*#") then
            out[#out + 1] = line
        end
    end
    return table.concat(out, "\n")
end

local quiToc = stripTocComments(readAll("QUI.toc"))
local optToc = stripTocComments(readAll("QUI_Options/QUI_Options.toc"))

local rtEnPos = assert(quiToc:find("core\\locale\\enUS.lua", 1, true))
local rtLocPos = assert(quiToc:find("core\\locale\\locale.lua", 1, true))
check("QUI.toc loads runtime enUS before locale.lua", rtEnPos < rtLocPos)
check("QUI.toc does NOT load options locale files", not quiToc:find("core\\locale\\options\\", 1, true))
for _, loc in ipairs(LOCALES) do
    local p = quiToc:find("core\\locale\\" .. loc .. ".lua", 1, true)
    check("QUI.toc loads runtime " .. loc .. " between enUS and locale.lua",
        p ~= nil and rtEnPos < p and p < rtLocPos)
end

local bootPos = assert(optToc:find("bootstrap.lua", 1, true))
local optEnPos = assert(optToc:find("..\\QUI\\core\\locale\\options\\enUS.lua", 1, true))
local applyPos = assert(optToc:find("..\\QUI\\core\\locale\\options\\apply.lua", 1, true))
local synPos = assert(optToc:find("search_synonyms.lua", 1, true))
local scPos = assert(optToc:find("search_cache.lua", 1, true))
local fwPos = assert(optToc:find("framework.lua", 1, true))
check("QUI_Options.toc loads options enUS after bootstrap", bootPos < optEnPos)
check("QUI_Options.toc loads options apply before search_synonyms/search_cache/framework",
    optEnPos < applyPos and applyPos < synPos and synPos < scPos and scPos < fwPos)
for _, loc in ipairs(LOCALES) do
    local p = optToc:find("..\\QUI\\core\\locale\\options\\" .. loc .. ".lua", 1, true)
    check("QUI_Options.toc loads options " .. loc .. " between enUS and apply.lua",
        p ~= nil and optEnPos < p and p < applyPos)
end

restoreGlobals()

if failures > 0 then
    io.stderr:write(("\nperf_01_locale_test: %d FAILED (%d passed)\n"):format(failures, passed))
    os.exit(1)
end

print(("OK: perf_01_locale_test (%d checks passed)"):format(passed))
