local ADDON_NAME, ns = ...

local _G = _G
local pairs = pairs
local type = type
local rawget = rawget
local rawset = rawset
local setmetatable = setmetatable

local function SetActionBarsChunkEnv(level, targetEnv)
    local nativeSetFenv = rawget(_G, "setfenv")
    if type(nativeSetFenv) == "function" and _VERSION == "Lua 5.1" then
        -- Avoid tail-calling setfenv so LuaJIT and PUC Lua 5.1 keep the same stack depth.
        local result = nativeSetFenv(level + 1, targetEnv)
        return result
    end
    ---@diagnostic disable-next-line: deprecated
    if not (debug and debug.getinfo and debug.getupvalue and debug.upvaluejoin) then
        return nil
    end
    local info = debug.getinfo(level + 1, "f")
    local fn = info and info.func
    if not fn then return nil end
    local i = 1
    while true do
        local name = debug.getupvalue(fn, i)
        if name == "_ENV" then
            ---@diagnostic disable-next-line: deprecated
            debug.upvaluejoin(fn, i, function() return targetEnv end, 1)
            return fn
        elseif name == nil then
            return nil
        end
        i = i + 1
    end
end

local env = ns.ActionBarsEnv
if not env then
    env = { __declared = {} }
    ns.ActionBarsEnv = env
elseif not env.__declared then
    env.__declared = {}
end

local declared = env.__declared

-- Pre-seed immutable standard Lua 5.1 globals directly onto env so all ActionBars
-- chunks resolve them via C-level hash lookup on env without invoking __index.
local STANDARD_BUILTINS = {
    _G = _G,
    pairs = pairs,
    ipairs = ipairs,
    next = next,
    type = type,
    tonumber = tonumber,
    tostring = tostring,
    pcall = pcall,
    xpcall = xpcall,
    rawget = rawget,
    rawset = rawset,
    rawequal = rawequal,
    select = select,
    unpack = unpack,
    setmetatable = setmetatable,
    getmetatable = getmetatable,
    error = error,
    assert = assert,
    math = math,
    string = string,
    table = table,
}
for k, v in pairs(STANDARD_BUILTINS) do
    if rawget(env, k) == nil and not declared[k] then
        rawset(env, k, v)
    end
end

-- Pre-seed WoW Lua aliases and namespace tables when already present directly on _G.
-- rawget(_G, k) avoids triggering catch-all _G.__index metatables used in unit tests.
local OPTIONAL_GLOBALS = {
    "wipe", "format", "strmatch", "strfind", "strsub", "strsplit",
    "strtrim", "strlower", "strupper", "tinsert", "tremove", "bit",
    "floor", "ceil", "min", "max", "abs",
}
for i = 1, #OPTIONAL_GLOBALS do
    local k = OPTIONAL_GLOBALS[i]
    if rawget(env, k) == nil and not declared[k] then
        local v = rawget(_G, k)
        if v ~= nil then
            rawset(env, k, v)
        end
    end
end

-- Keep replaceable WoW API namespaces (C_ActionBar, C_LossOfControl,
-- C_SpellActivationOverlay, C_Spell, C_Timer, etc.) dynamically resolved via
-- _G so test/runtime replacements are always observed immediately.

-- Upvalue `declared` and `_G` directly so remaining _G lookups skip rawget(tbl, "__declared").
local function ActionBarsEnvIndex(_, key)
    if declared[key] then
        return nil
    end
    return _G[key]
end

setmetatable(env, { __index = ActionBarsEnvIndex })
env.ADDON_NAME = ADDON_NAME
env.ns = ns
env.SetChunkEnv = SetActionBarsChunkEnv
