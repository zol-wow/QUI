-- Run: lua5.1 tools/test_i18n_extract.lua
local failures = 0
local function check(n, c) if c then print("ok   - "..n) else failures=failures+1; print("FAIL - "..n) end end

local X = assert(loadfile("tools/i18n/extract_strings.lua"))()  -- returns module table
local loadString = loadstring or load

-- collectKeys(sourceText) -> set of keys. Localization uses explicit ns.L["..."] ONLY.
local src = [[
    local label = ns.L["Show tooltips"]
    Shared.BuildSettingRow(s.frame, ns.L["Switch Profile"], w)
    print(ns.L['Profile reset. Please /reload.'])
    local dyn = ns.L[varKey]               -- dynamic, must be ignored
    local layout = MakeLayout(content)     -- overloaded bareword L is common in this repo
    local also = layout["Not A Key"]       -- bareword index, must be ignored
    local foreign = Foo.L["Foreign Key"]   -- foreign L table, must be ignored
    local bareword = L["Bareword Ignored"] -- bareword L (aliased elsewhere), must be ignored
    local arrow = ns.L["A\226\134\146Z"]
    local dash = ns.L["Ready — go"]
    local quote = ns.L["QUI\"Test"]
]]
local keys = X.collectKeys(src)
check("finds double-quote ns.L key", keys["Show tooltips"] == true)
check("finds row label ns.L key",    keys["Switch Profile"] == true)
check("finds single-quote ns.L key", keys["Profile reset. Please /reload."] == true)
check("ignores dynamic ns.L[var]",   keys["varKey"] == nil)
check("ignores bareword layout idx", keys["Not A Key"] == nil)
check("ignores foreign Foo.L",       keys["Foreign Key"] == nil)
check("ignores bareword L[...]",     keys["Bareword Ignored"] == nil)
check("decodes decimal byte escapes", keys["A→Z"] == true)
check("keeps utf8 literals intact", keys["Ready — go"] == true)
check("decodes escaped quote", keys["QUI\"Test"] == true)

-- collectStringLiterals ignores comments and long brackets, decodes escapes
local litSrc = [[
    -- don't treat "Commented" as a literal
    --[==[ "Block Commented" ]==]
    local longStr = [=[ "Long String" ]=]
    local a = "Real Literal"
    local b = 'Single Literal'
    local c = "Escaped \"Quote\"\nLine2"
]]
local lits = X.collectStringLiterals(litSrc)
check("collectStringLiterals finds double-quoted", lits["Real Literal"] == true)
check("collectStringLiterals finds single-quoted", lits["Single Literal"] == true)
check("collectStringLiterals decodes escapes",     lits['Escaped "Quote"\nLine2'] == true)
check("collectStringLiterals skips line comments", lits["Commented"] == nil)
check("collectStringLiterals skips block comments", lits["Block Commented"] == nil)
check("collectStringLiterals skips long strings",  lits["Long String"] == nil)

-- classifyKeys partitions into disjoint runtime + options buckets
local optionsFiles = { ["QUI_Options/page.lua"] = true }
local runtime, options = X.classifyKeys({
    ["core/runtime.lua"] = [[
        local a = ns.L["Runtime Only"]
        local b = ns.L["Shared Key"]
        local def = { label = "Dynamic Runtime Key" }
    ]],
    ["QUI_Options/page.lua"] = [[
        local b = ns.L["Shared Key"]
        local c = ns.L["Options Only"]
        local d = ns.L["Dynamic Runtime Key"]
    ]],
}, optionsFiles)

local rtSet, optSet = {}, {}
for _, k in ipairs(runtime) do rtSet[k] = true end
for _, k in ipairs(options) do optSet[k] = true end

check("runtime-only key in runtime",           rtSet["Runtime Only"] == true and not optSet["Runtime Only"])
check("options-only key in options",           optSet["Options Only"] == true and not rtSet["Options Only"])
check("shared key in runtime only",            rtSet["Shared Key"] == true and not optSet["Shared Key"])
check("dynamic literal promoted to runtime",   rtSet["Dynamic Runtime Key"] == true and not optSet["Dynamic Runtime Key"])
check("runtime and options counts exact",      #runtime == 3 and #options == 1)

-- formatEnUS emits self-gated, long-bracket packed Lua
local sampleKeys = { 'Alpha "Q"', "Beta\\Slash", "Line1\nLine2", "Ready — go" }
local formatted = X.formatEnUS(sampleKeys, "core/locale/enUS.lua", "keys")
local chunk = assert(loadString(formatted, "@test_enUS.lua"))

local prevGetLocale, prevQUIDB = _G.GetLocale, _G.QUIDB

_G.GetLocale = function() return "enUS" end
_G.QUIDB = nil
local nsEnUS = {}
chunk("QUI", nsEnUS)
check("formatEnUS fast-path skips enUS", nsEnUS.LocaleData == nil)

_G.GetLocale = function() return "enGB" end
_G.QUIDB = nil
local nsEnGB = {}
chunk("QUI", nsEnGB)
check("formatEnUS fast-path skips enGB", nsEnGB.LocaleData == nil)

_G.GetLocale = function() return "enUS" end
_G.QUIDB = { global = { selectedLocale = "deDE" } }
local nsOverride = {}
chunk("QUI", nsOverride)
check("formatEnUS honors selectedLocale override", nsOverride.LocaleData and #nsOverride.LocaleData.keys == #sampleKeys)
check("formatEnUS round-trips quotes",    nsOverride.LocaleData.keys[1] == sampleKeys[1])
check("formatEnUS round-trips backslash", nsOverride.LocaleData.keys[2] == sampleKeys[2])
check("formatEnUS round-trips newline",   nsOverride.LocaleData.keys[3] == sampleKeys[3])
check("formatEnUS round-trips utf8",      nsOverride.LocaleData.keys[4] == sampleKeys[4])

_G.GetLocale, _G.QUIDB = prevGetLocale, prevQUIDB

if failures > 0 then os.exit(1) end
print("\nextract tests passed")
