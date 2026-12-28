local ADDON_NAME, ns = ...

local DeepCopy = ns.Helpers.DeepCopy
local GLOBAL_SHIPPED_DEFAULTS_KEY = "_shippedProfileDefaults"
local GLOBAL_SHIPPED_DEFAULTS_BLOB_KEY = "_shippedProfileDefaultsBlob"
local GLOBAL_SHIPPED_DEFAULTS_HASH_KEY = "_shippedProfileDefaultsHash"
local PROFILE_SHIPPED_DEFAULTS_HASH_KEY = "_shippedDefaultsHash"
local SHIPPED_DEFAULTS_BLOB_PREFIX = "QSD3:"

local type = type
local pairs = pairs
local rawget = rawget
local rawset = rawset
local setmetatable = setmetatable
local string_byte = string.byte
local string_format = string.format
local math_floor = math.floor
local math_frexp = math.frexp
local math_huge = math.huge

ns.Compatibility = ns.Compatibility or {}

local stats = {
    fastPathHits = 0,
    pinRecursiveCalls = 0,
    deepEqualCalls = 0,
    snapshotWrites = 0,
    blobEncodes = 0,
    blobDecodes = 0,
}
ns.Compatibility._stats = stats

function ns.Compatibility.ResetStats()
    stats.fastPathHits = 0
    stats.pinRecursiveCalls = 0
    stats.deepEqualCalls = 0
    stats.snapshotWrites = 0
    stats.blobEncodes = 0
    stats.blobDecodes = 0
end

-- Pure Lua 5.1 order-independent 62-bit structural hash (exact in IEEE-754 double,
-- both halves strictly < 2^31 for portable 32-bit C printf "%08x" formatting).
-- Uses full 53-bit significand + exponent decomposition for numbers and non-linear
-- quadratic key-value mixing (< 2^26^2 < 2^52) before commutative per-table summing
-- so pairs() order never affects output while swapping values between keys always does.
local HASH_MOD1 = 2147483647 -- 2^31 - 1 (Mersenne prime < 2^31)
local HASH_MOD2 = 2147483629 -- largest prime < 2^31 - 1
local MIX_P1 = 67108859      -- largest prime < 2^26 (67108859^2 < 2^52 < 2^53)
local MIX_P2 = 67108819      -- second prime < 2^26

local function HashString(s, cache1, cache2)
    local h1 = cache1[s]
    if h1 then
        return h1, cache2[s]
    end
    local len = #s
    h1 = (5381 * 131 + len + 17) % HASH_MOD1
    local h2 = (2166136 * 257 + len + 31) % HASH_MOD2
    local i = 1
    while i <= len do
        local b1, b2, b3, b4 = string_byte(s, i, i + 3)
        if b4 then
            local w = b1 + b2 * 256 + b3 * 65536 + b4 * 16777216
            h1 = (h1 * 131 + w) % HASH_MOD1
            h2 = (h2 * 257 + w) % HASH_MOD2
            i = i + 4
        else
            local w = b1 + (b2 or 0) * 256 + (b3 or 0) * 65536
            h1 = (h1 * 131 + w) % HASH_MOD1
            h2 = (h2 * 257 + w) % HASH_MOD2
            break
        end
    end
    cache1[s] = h1
    cache2[s] = h2
    return h1, h2
end

local function HashNumber(v)
    if v ~= v then
        return 1111111, 2222222
    elseif v == math_huge then
        return 3333331, 4444447
    elseif v == -math_huge then
        return 5555551, 6666661
    elseif v == 0 then
        return 7919, 104729
    end
    local sign = v < 0 and 1 or 0
    local m, e = math_frexp(sign == 1 and -v or v)
    local scaled = m * 134217728 -- 2^27, exact top 27 bits of 53-bit significand
    local hi = math_floor(scaled)
    local lo = math_floor((scaled - hi) * 67108864 + 0.5) -- exact bottom 26 bits
    local expNorm = (e + 1075) % 4096
    local h1 = (((hi * 131 + lo) % HASH_MOD1) * 257 + expNorm * 17 + sign * 31 + 7919) % HASH_MOD1
    local h2 = (((lo * 257 + hi) % HASH_MOD2) * 131 + expNorm * 29 + sign * 53 + 104729) % HASH_MOD2
    return h1, h2
end

local function HashTable(t, cache1, cache2, seen)
    if seen[t] then
        return 7777771, 8888887
    end
    seen[t] = true

    local sum1, sum2 = 0, 0
    local count = 0
    for k, v in pairs(t) do
        count = count + 1
        local kh1, kh2
        local tk = type(k)
        if tk == "string" then
            kh1, kh2 = HashString(k, cache1, cache2)
            kh1 = (kh1 + 11) % HASH_MOD1
        elseif tk == "number" then
            kh1, kh2 = HashNumber(k)
            kh1 = (kh1 + 23) % HASH_MOD1
        elseif tk == "boolean" then
            if k then
                kh1, kh2 = 1938471, 8472913
            else
                kh1, kh2 = 9182737, 3819271
            end
        else
            kh1, kh2 = 314159, 271828
        end

        local vh1, vh2
        local tv = type(v)
        if tv == "table" then
            vh1, vh2 = HashTable(v, cache1, cache2, seen)
            vh1 = (vh1 + 41) % HASH_MOD1
        elseif tv == "string" then
            vh1, vh2 = HashString(v, cache1, cache2)
            vh1 = (vh1 + 53) % HASH_MOD1
        elseif tv == "number" then
            vh1, vh2 = HashNumber(v)
            vh1 = (vh1 + 67) % HASH_MOD1
        elseif tv == "boolean" then
            if v then
                vh1, vh2 = 2938471, 9472913
            else
                vh1, vh2 = 8182737, 4819271
            end
        else
            vh1, vh2 = 628318, 543656
        end

        local m1 = (kh1 + vh1 * 131 + vh2 * 17 + 7) % MIX_P1
        local e1 = (m1 * m1 + kh2 * 257 + vh1 * 31 + 19) % HASH_MOD1
        local m2 = (kh2 + vh2 * 257 + kh1 * 29 + 13) % MIX_P2
        local e2 = (m2 * m2 + vh1 * 131 + kh1 * 43 + 37) % HASH_MOD2
        sum1 = (sum1 + e1) % HASH_MOD1
        sum2 = (sum2 + e2) % HASH_MOD2
    end

    seen[t] = nil
    return (sum1 * 131 + count * 17 + 97) % HASH_MOD1,
        (sum2 * 257 + count * 31 + 193) % HASH_MOD2
end

local function ComputeDefaultsFingerprint(tbl)
    if type(tbl) ~= "table" then return nil end
    local cache1, cache2, seen = {}, {}, {}
    local h1, h2 = HashTable(tbl, cache1, cache2, seen)
    return string_format("%08x%08x", h1, h2)
end

ns.Compatibility.ComputeDefaultsFingerprint = ComputeDefaultsFingerprint

local function GetCurrentStructuralFingerprint()
    local defaultsFingerprint = ns.DEFAULTS_FINGERPRINT
    if type(defaultsFingerprint) == "string" and defaultsFingerprint ~= "" then
        return defaultsFingerprint
    end
    local profileDefaults = ns.defaults and ns.defaults.profile
    if type(profileDefaults) ~= "table" then return nil end
    return ComputeDefaultsFingerprint(profileDefaults)
end

local function GetCurrentDefaultsFingerprint()
    local defaultsFingerprint = GetCurrentStructuralFingerprint()
    if not defaultsFingerprint then return nil end
    local version = _G.QUI and _G.QUI.versionString
    if type(version) == "string" and version ~= "" then
        return version .. ":" .. defaultsFingerprint
    end
    return defaultsFingerprint
end

ns.Compatibility.GetCurrentDefaultsFingerprint = GetCurrentDefaultsFingerprint

local function GetCodecLibs()
    local libStub = _G.LibStub
    if type(libStub) ~= "function" and type(libStub) ~= "table" then
        return nil, nil
    end
    local aceSerializer = libStub("AceSerializer-3.0", true)
    local libDeflate = libStub("LibDeflate", true)
    if not (aceSerializer and libDeflate) then
        return nil, nil
    end
    return aceSerializer, libDeflate
end

local wildcardFirstKey = setmetatable({}, { __mode = "k" })

local function GetWildcardFirstKey(layer)
    local cached = wildcardFirstKey[layer]
    if cached == "*" or cached == "**" then
        return cached
    end
    for wk in pairs(layer) do
        if wk == "*" or wk == "**" then
            return wk
        end
    end
    return nil
end

local function CollectWildcardOrderTree(tbl, seen)
    if type(tbl) ~= "table" then return nil end
    if seen then
        if seen[tbl] then return nil end
    else
        seen = {}
    end
    seen[tbl] = true
    local order = nil
    if rawget(tbl, "*") ~= nil and rawget(tbl, "**") ~= nil then
        order = GetWildcardFirstKey(tbl)
    end
    local children = nil
    for k, v in pairs(tbl) do
        if type(v) == "table" then
            local childNode = CollectWildcardOrderTree(v, seen)
            if childNode then
                if not children then children = {} end
                children[k] = childNode
            end
        end
    end
    seen[tbl] = nil
    if order or children then
        return { o = order, c = children }
    end
    return nil
end

local function ApplyWildcardOrderTree(tbl, node)
    if type(tbl) ~= "table" or type(node) ~= "table" then return end
    local order = node.o
    if order == "*" or order == "**" then
        wildcardFirstKey[tbl] = order
    end
    local children = node.c
    if type(children) == "table" then
        for k, childNode in pairs(children) do
            local childTbl = rawget(tbl, k)
            if type(childTbl) == "table" and type(childNode) == "table" then
                ApplyWildcardOrderTree(childTbl, childNode)
            end
        end
    end
end

local function EncodeShippedDefaultsSnapshot(tbl)
    if type(tbl) ~= "table" then return nil end
    local aceSerializer, libDeflate = GetCodecLibs()
    if not (aceSerializer and libDeflate) then return nil end
    local checksum = ComputeDefaultsFingerprint(tbl)
    if type(checksum) ~= "string" or #checksum ~= 16 then return nil end
    local orderTree = CollectWildcardOrderTree(tbl)
    local serialized = orderTree and aceSerializer:Serialize(tbl, orderTree) or aceSerializer:Serialize(tbl)
    if type(serialized) ~= "string" then return nil end
    local compressed = libDeflate:CompressDeflate(serialized)
    if type(compressed) ~= "string" then return nil end
    local encoded = libDeflate:EncodeForPrint(compressed)
    if type(encoded) ~= "string" or encoded == "" then return nil end
    stats.blobEncodes = stats.blobEncodes + 1
    return SHIPPED_DEFAULTS_BLOB_PREFIX .. checksum .. ":" .. tostring(#encoded) .. ":" .. encoded
end

local function IsValidCompactBlobHeader(blob, expectedStructuralHash)
    if type(blob) ~= "string" then return false end
    local expectedPrefix = SHIPPED_DEFAULTS_BLOB_PREFIX .. expectedStructuralHash .. ":"
    local prefixLen = #expectedPrefix
    if #blob <= prefixLen or blob:sub(1, prefixLen) ~= expectedPrefix then
        return false
    end
    local lenStr, payloadStart = blob:match("^(%d+):()", prefixLen + 1)
    if not lenStr or not payloadStart then return false end
    local expectedLen = tonumber(lenStr)
    if not expectedLen or expectedLen <= 0 then return false end
    return (#blob - payloadStart + 1) == expectedLen
end

local function DecodeShippedDefaultsSnapshot(blob)
    if type(blob) ~= "string" then return nil, "corrupt" end
    local embeddedSum, payload
    local sum3, lenStr3, payload3 = blob:match("^QSD3:(%x+):(%d+):(.+)$")
    if sum3 and lenStr3 and payload3 then
        local expectedLen = tonumber(lenStr3)
        if #sum3 ~= 16 or not expectedLen or #payload3 ~= expectedLen then
            return nil, "corrupt"
        end
        embeddedSum, payload = sum3, payload3
    else
        local sum2, payload2 = blob:match("^QSD2:(%x+):(.+)$")
        if not sum2 or #sum2 ~= 16 or not payload2 or payload2 == "" then
            return nil, "corrupt"
        end
        embeddedSum, payload = sum2, payload2
    end
    local aceSerializer, libDeflate = GetCodecLibs()
    if not (aceSerializer and libDeflate) then return nil, "no_codec" end
    stats.blobDecodes = stats.blobDecodes + 1
    local compressed = libDeflate:DecodeForPrint(payload)
    if type(compressed) ~= "string" then return nil, "corrupt" end
    local serialized = libDeflate:DecompressDeflate(compressed)
    if type(serialized) ~= "string" then return nil, "corrupt" end
    local valid, tbl, orderTree = aceSerializer:Deserialize(serialized)
    if not valid or type(tbl) ~= "table" then return nil, "corrupt" end
    if ComputeDefaultsFingerprint(tbl) ~= embeddedSum then
        return nil, "corrupt"
    end
    if type(orderTree) == "table" then
        ApplyWildcardOrderTree(tbl, orderTree)
    end
    return tbl, nil
end

function ns.Compatibility.CreateDatabase(defaults)
    local isForever = ns.Client and ns.Client.isForever
    local previousProfiles = isForever and QUIDB and DeepCopy(QUIDB.profileKeys or {})
    local db = LibStub("AceDB-3.0"):New("QUIDB", defaults, true)
    if not isForever then return db end

    local characterKey = db.keys.char
    local legacyName = UnitName("player")
    local unmodifiedName = _G.UnitNameUnmodified("player")
    if issecretvalue(legacyName) then legacyName = characterKey end
    if issecretvalue(unmodifiedName) then unmodifiedName = characterKey end
    local legacyKeys = {
        characterKey .. " - " .. db.keys.realm,
        legacyName .. " - " .. db.keys.realm,
        unmodifiedName .. " - " .. db.keys.realm,
        characterKey .. " - " .. GetRealmName(),
        legacyName .. " - " .. GetRealmName(),
        unmodifiedName .. " - " .. GetRealmName(),
    }

    local function CopyCharacter(store)
        local characters = store.char
        if characters and characters[characterKey] == nil then
            for _, legacyKey in ipairs(legacyKeys) do
                if type(characters[legacyKey]) == "table" then
                    characters[characterKey] = DeepCopy(characters[legacyKey])
                    break
                end
            end
        end
    end
    CopyCharacter(db.sv)
    for _, namespace in pairs(db.sv.namespaces or {}) do
        CopyCharacter(namespace)
    end

    local profile
    for _, legacyKey in ipairs(legacyKeys) do
        if previousProfiles and previousProfiles[legacyKey] ~= nil then
            profile = previousProfiles[legacyKey]
            break
        end
    end
    if previousProfiles and previousProfiles[characterKey] == nil and type(profile) == "string"
        and _G.strlenutf8(profile) > 0 and not profile:find("^ +$")
        and (_G.strlenutf8(profile) <= 50 or (db.sv.profiles and type(db.sv.profiles[profile]) == "table")) then
        db:SetProfile(profile)
    end
    return db
end

local StampOldDefaults

local function DeepEqual(a, b)
    stats.deepEqualCalls = stats.deepEqualCalls + 1
    if a == b then return true end
    if type(a) ~= "table" or type(b) ~= "table" then return false end
    for k, v in pairs(a) do
        if not DeepEqual(v, b[k]) then return false end
    end
    for k in pairs(b) do
        if a[k] == nil then return false end
    end
    return true
end

local function AppendWildcardTables(layer, childLayers)
    local s = rawget(layer, "*")
    local ds = rawget(layer, "**")
    if type(s) == "table" and type(ds) == "table" then
        if not childLayers then childLayers = {} end
        if GetWildcardFirstKey(layer) == "*" then
            childLayers[#childLayers + 1] = s
            childLayers[#childLayers + 1] = ds
        else
            childLayers[#childLayers + 1] = ds
            childLayers[#childLayers + 1] = s
        end
        return childLayers
    end
    if type(s) == "table" then
        if not childLayers then childLayers = {} end
        childLayers[#childLayers + 1] = s
    end
    if type(ds) == "table" then
        if not childLayers then childLayers = {} end
        childLayers[#childLayers + 1] = ds
    end
    return childLayers
end

local function ResolveLayerEntry(layers, key, hasConcreteTable, rawIsFalse)
    local childLayers = nil
    local curKind, curScalar = "none", nil
    if hasConcreteTable then
        curKind = "table"
    elseif rawIsFalse then
        curKind = "scalar"
        curScalar = false
    end
    local wildcardFallback = nil
    for i = 1, #layers do
        local layer = layers[i]
        local v = rawget(layer, key)
        if type(v) == "table" then
            if curKind == "none" or (curKind == "scalar" and curScalar == false) then
                -- AceDB copyDefaults (`if not rawget(dest, k) then rawset(dest, k, {}) end`)
                -- replaces both nil and false with a fresh table when a later layer supplies a table.
                curKind = "table"
                curScalar = nil
            end
            if curKind == "table" then
                if not childLayers then childLayers = {} end
                childLayers[#childLayers + 1] = v
                local ds = rawget(layer, "**")
                if type(ds) == "table" then
                    childLayers[#childLayers + 1] = ds
                end
            end
        elseif v ~= nil then
            if curKind == "none" then
                curKind = "scalar"
                curScalar = v
            elseif curKind == "table" and v == false then
                -- AceDB copyDefaults (`if not rawget(src, dk) and type(dv) == "table"`)
                -- treats an explicit false default as absent for '*' / '**' table wildcards.
                childLayers = AppendWildcardTables(layer, childLayers)
            end
        elseif curKind == "table" then
            childLayers = AppendWildcardTables(layer, childLayers)
        elseif curKind == "none" then
            -- AceDB attaches a metatable for '*' / '**' (scalar OR table) in pairs(layer)
            -- order; the second (last) wildcard visited owns the __index metatable on dest.
            local s = rawget(layer, "*")
            local ds = rawget(layer, "**")
            if s ~= nil and ds ~= nil then
                if GetWildcardFirstKey(layer) == "*" then
                    wildcardFallback = ds
                else
                    wildcardFallback = s
                end
            elseif s ~= nil then
                wildcardFallback = s
            elseif ds ~= nil then
                wildcardFallback = ds
            end
        end
    end
    if curKind == "table" then
        if childLayers then
            return "table", childLayers
        end
        return "none", nil
    end
    if curKind == "scalar" then
        return "scalar", curScalar
    end
    if wildcardFallback ~= nil then
        if type(wildcardFallback) == "table" then
            return "table", { wildcardFallback }
        end
        return "scalar", wildcardFallback
    end
    return "none", nil
end

local function MaterializeLayers(layers)
    local out = {}
    local visited = {}
    for i = 1, #layers do
        local layer = layers[i]
        for k in pairs(layer) do
            if k ~= "*" and k ~= "**" and not visited[k] then
                visited[k] = true
                local kind, val = ResolveLayerEntry(layers, k, false)
                if kind == "table" then
                    out[k] = MaterializeLayers(val)
                elseif kind == "scalar" then
                    out[k] = val
                end
            end
        end
    end
    return out
end

local function PinDefaultsLayers(oldLayers, newLayers, rawNode, oldIsVirtual)
    if rawNode ~= nil then
        stats.pinRecursiveCalls = stats.pinRecursiveCalls + 1
    end
    local created = nil
    local visited = {}

    -- Step A: All explicit keys defined in any layer of oldLayers.
    for i = 1, #oldLayers do
        local layer = oldLayers[i]
        for key in pairs(layer) do
            if key ~= "*" and key ~= "**" and not visited[key] then
                visited[key] = true
                local rawVal = nil
                if rawNode ~= nil then
                    rawVal = rawget(rawNode, key)
                end
                local hasConcreteTable = type(rawVal) == "table"
                if rawVal == nil or hasConcreteTable or rawVal == false then
                    local rawIsFalse = rawVal == false
                    local oldHasConcrete = (not oldIsVirtual) and hasConcreteTable
                    local oldKind, oldVal = ResolveLayerEntry(oldLayers, key, oldHasConcrete, (not oldIsVirtual) and rawIsFalse)
                    local newKind, newVal = ResolveLayerEntry(newLayers, key, hasConcreteTable, rawIsFalse)
                    if newKind == "none" then
                        -- Key removed from current defaults; do not pin.
                    elseif oldKind == "table" and newKind == "table" then
                        if hasConcreteTable then
                            PinDefaultsLayers(oldVal, newVal, rawVal, oldIsVirtual)
                        else
                            local sub = PinDefaultsLayers(oldVal, newVal, nil, true)
                            if sub then
                                -- Materializing a previously absent branch as a concrete table
                                -- activates any earlier layer's '*' / '**' wildcard in newLayers
                                -- during AceDB copyDefaults; re-evaluate against concrete newLayers
                                -- while keeping oldIsVirtual=true so old defaults are NOT reinterpreted
                                -- as concrete.
                                local concreteKind, concreteNewVal = ResolveLayerEntry(newLayers, key, true)
                                if concreteKind == "table" then
                                    local layersDiffer = (#concreteNewVal ~= #newVal)
                                    if not layersDiffer then
                                        for li = 1, #concreteNewVal do
                                            if concreteNewVal[li] ~= newVal[li] then
                                                layersDiffer = true
                                                break
                                            end
                                        end
                                    end
                                    if layersDiffer then
                                        PinDefaultsLayers(oldVal, concreteNewVal, sub, true)
                                    end
                                end
                                if rawNode ~= nil then
                                    rawset(rawNode, key, sub)
                                else
                                    if not created then created = {} end
                                    created[key] = sub
                                end
                            end
                        end
                    elseif rawVal == nil then
                        local pinVal = nil
                        local shouldPin = false
                        if oldKind == "scalar" and newKind == "scalar" then
                            if not DeepEqual(oldVal, newVal) then
                                pinVal = oldVal
                                shouldPin = true
                            end
                        elseif oldKind == "scalar" and newKind == "table" then
                            pinVal = oldVal
                            shouldPin = true
                        elseif oldKind == "table" and newKind == "scalar" then
                            pinVal = MaterializeLayers(oldVal)
                            shouldPin = true
                        end
                        if shouldPin then
                            if rawNode ~= nil then
                                rawset(rawNode, key, pinVal)
                            else
                                if not created then created = {} end
                                created[key] = pinVal
                            end
                        end
                    elseif rawVal == false and oldKind == "table" and newKind == "scalar" then
                        local pinVal = MaterializeLayers(oldVal)
                        if rawNode ~= nil then
                            rawset(rawNode, key, pinVal)
                        else
                            if not created then created = {} end
                            created[key] = pinVal
                        end
                    end
                end
            end
        end
    end

    -- Step B: Existing concrete subtables in rawNode not explicitly named in oldLayers
    -- (covers '*' and '**' concrete entries, plus '*' <-> explicit and '**' <-> explicit transitions).
    if rawNode ~= nil and not oldIsVirtual then
        for concreteKey, concreteVal in pairs(rawNode) do
            if concreteKey ~= "*" and concreteKey ~= "**"
                and not visited[concreteKey]
                and type(concreteVal) == "table" then
                local oldKind, oldVal = ResolveLayerEntry(oldLayers, concreteKey, true)
                if oldKind == "table" then
                    local newKind, newVal = ResolveLayerEntry(newLayers, concreteKey, true)
                    if newKind == "table" then
                        PinDefaultsLayers(oldVal, newVal, concreteVal, false)
                    end
                end
            end
        end
    end

    return created
end

local function PinTrackedDefaults(rawProfile, fallbackShadow)
    local profileShadow = rawget(rawProfile, "_shippedDefaults")
    local shadow = type(profileShadow) == "table" and profileShadow or fallbackShadow
    if type(shadow) ~= "table" then return end
    if not (ns.defaults and ns.defaults.profile) then return end
    PinDefaultsLayers({ shadow }, { ns.defaults.profile }, rawProfile)
end

local function GetGlobalShippedDefaultsSnapshot(db)
    local global = db and db.global
    if type(global) ~= "table" then return nil, nil end
    local shadow = global[GLOBAL_SHIPPED_DEFAULTS_KEY]
    if type(shadow) == "table" then
        return shadow, nil
    end
    local blob = global[GLOBAL_SHIPPED_DEFAULTS_BLOB_KEY]
    if type(blob) == "string" then
        return DecodeShippedDefaultsSnapshot(blob)
    end
    return nil, nil
end

-- Weak-keyed in-memory cache for table-mode DBs (e.g. unit tests calling
-- RunShippedDefaultsMaintenance repeatedly without compact storage).
local _lastTableMaintained = setmetatable({}, { __mode = "k" })

local function ShouldUseCompactStorage(db, opts)
    if type(opts) == "table" and opts.compact ~= nil then
        return opts.compact == true
    end
    local global = db and db.global
    if type(global) == "table" and (
        type(global[GLOBAL_SHIPPED_DEFAULTS_BLOB_KEY]) == "string"
        or type(global[GLOBAL_SHIPPED_DEFAULTS_HASH_KEY]) == "string"
    ) then
        return true
    end
    return false
end

local function ProfileNeedsMaintenance(rawProfile, expectedHash)
    if type(rawProfile) ~= "table" then return false end
    local ver = rawget(rawProfile, "_defaultsVersion")
    if type(ver) ~= "number" or ver < 3 then
        return true
    end
    if rawget(rawProfile, "_shippedDefaults") ~= nil then
        return true
    end
    if expectedHash and rawget(rawProfile, PROFILE_SHIPPED_DEFAULTS_HASH_KEY) ~= expectedHash then
        return true
    end
    return false
end

local function ProfilesNeedMaintenance(db, expectedHash)
    local profiles = db and db.sv and db.sv.profiles
    if type(profiles) == "table" then
        for _, rawProfile in pairs(profiles) do
            if ProfileNeedsMaintenance(rawProfile, expectedHash) then
                return true
            end
        end
        return false
    end

    return ProfileNeedsMaintenance(db and db.profile, expectedHash)
end

local function WriteGlobalShippedDefaultsSnapshot(db, useCompact, currentHash)
    if not db then return end
    local currentDefaults = ns.defaults and ns.defaults.profile
    if type(currentDefaults) ~= "table" then return end

    if not db.global then
        db.global = {}
    end

    if useCompact then
        local blob = EncodeShippedDefaultsSnapshot(currentDefaults)
        if type(blob) == "string" then
            db.global[GLOBAL_SHIPPED_DEFAULTS_BLOB_KEY] = blob
            db.global[GLOBAL_SHIPPED_DEFAULTS_HASH_KEY] = currentHash
            db.global[GLOBAL_SHIPPED_DEFAULTS_KEY] = nil
            _lastTableMaintained[db.global] = nil
            stats.snapshotWrites = stats.snapshotWrites + 1
            return
        end
        -- Codecs unavailable: preserve any existing compact snapshot untouched so
        -- previous shipped defaults are never discarded before they can be decoded.
        if type(db.global[GLOBAL_SHIPPED_DEFAULTS_BLOB_KEY]) == "string" then
            return
        end
        db.global[GLOBAL_SHIPPED_DEFAULTS_HASH_KEY] = nil
    else
        -- Explicit table mode: clear any obsolete compact metadata.
        db.global[GLOBAL_SHIPPED_DEFAULTS_BLOB_KEY] = nil
        db.global[GLOBAL_SHIPPED_DEFAULTS_HASH_KEY] = nil
    end

    local existing = db.global[GLOBAL_SHIPPED_DEFAULTS_KEY]
    if type(existing) == "table" and DeepEqual(existing, currentDefaults) then
        if currentHash then
            _lastTableMaintained[db.global] = { hash = currentHash, snapshot = existing }
        end
        return
    end

    local copied = DeepCopy(currentDefaults)
    local orderTree = CollectWildcardOrderTree(currentDefaults)
    if orderTree then
        ApplyWildcardOrderTree(copied, orderTree)
    end
    db.global[GLOBAL_SHIPPED_DEFAULTS_KEY] = copied
    stats.snapshotWrites = stats.snapshotWrites + 1
    if currentHash then
        _lastTableMaintained[db.global] = { hash = currentHash, snapshot = copied }
    end
end

local function PruneShippedDefaultsSnapshot(rawProfile)
    if type(rawProfile) ~= "table" then return end
    rawset(rawProfile, "_shippedDefaults", nil)
end

local function PruneShippedDefaultsSnapshotAll(db)
    if not db then return end

    local profiles = db.sv and db.sv.profiles
    if type(profiles) == "table" then
        for _, rawProfile in pairs(profiles) do
            PruneShippedDefaultsSnapshot(rawProfile)
        end
        return
    end

    PruneShippedDefaultsSnapshot(db.profile)
end

local function RunShippedDefaultsMaintenance(db, opts)
    if not db then return end
    local currentDefaults = ns.defaults and ns.defaults.profile
    local useCompact = ShouldUseCompactStorage(db, opts)
    local structuralHash = type(currentDefaults) == "table" and GetCurrentStructuralFingerprint() or nil
    local currentHash = type(currentDefaults) == "table" and GetCurrentDefaultsFingerprint() or nil
    local global = db.global

    local snapshotMatchesCurrent = false
    if currentHash and type(global) == "table" then
        if useCompact then
            if global[GLOBAL_SHIPPED_DEFAULTS_HASH_KEY] == currentHash
                and global[GLOBAL_SHIPPED_DEFAULTS_KEY] == nil
                and structuralHash
                and IsValidCompactBlobHeader(global[GLOBAL_SHIPPED_DEFAULTS_BLOB_KEY], structuralHash) then
                snapshotMatchesCurrent = true
            end
        else
            local cached = _lastTableMaintained[global]
            local existing = global[GLOBAL_SHIPPED_DEFAULTS_KEY]
            if cached
                and cached.hash == currentHash
                and type(existing) == "table"
                and cached.snapshot == existing
                and global[GLOBAL_SHIPPED_DEFAULTS_BLOB_KEY] == nil
                and global[GLOBAL_SHIPPED_DEFAULTS_HASH_KEY] == nil then
                snapshotMatchesCurrent = true
            end
        end
    end

    local profileHashTarget = useCompact and currentHash or nil

    if snapshotMatchesCurrent then
        if not ProfilesNeedMaintenance(db, profileHashTarget) then
            stats.fastPathHits = stats.fastPathHits + 1
            return
        end
        -- Snapshot already equals currentDefaults: PinDefaultsRecursive(currentDefaults, currentDefaults)
        -- is a mathematical no-op, so only stamp v<3 / provenance-missing profiles and consume per-profile shadows.
        StampOldDefaults(db, nil, profileHashTarget)
        PruneShippedDefaultsSnapshotAll(db)
        return
    end

    local fallbackShadow, decodeErr = GetGlobalShippedDefaultsSnapshot(db)
    if decodeErr == "no_codec" then
        -- Compact blob cannot be decoded right now because LibDeflate/AceSerializer is absent.
        -- Return without pruning per-profile _shippedDefaults or advancing hashes so both
        -- global and profile-specific provenance stay intact until codecs are available.
        return
    end

    -- If legacy _shippedProfileDefaults coexists with a compact blob, an older build without
    -- compact-snapshot support ran AFTER our build (and its AceDB logout stripped values matching
    -- that older build's defaults). Pin every profile against that most-recent snapshot.
    StampOldDefaults(db, fallbackShadow, profileHashTarget)
    PruneShippedDefaultsSnapshotAll(db)
    WriteGlobalShippedDefaultsSnapshot(db, useCompact, currentHash)
end

ns.Compatibility.RunShippedDefaultsMaintenance = RunShippedDefaultsMaintenance

local function StampOldDefaultsOnRawProfile(rawProfile, fallbackShadow, stampHash)
    if not rawProfile then return end

    local currentVersion = rawProfile._defaultsVersion or 0
    if currentVersion >= 3 then
        PinTrackedDefaults(rawProfile, fallbackShadow)
        if stampHash then
            rawset(rawProfile, PROFILE_SHIPPED_DEFAULTS_HASH_KEY, stampHash)
        end
        return
    end

    local hasData = false
    for k in pairs(rawProfile) do
        if k ~= "_defaultsVersion" and k ~= PROFILE_SHIPPED_DEFAULTS_HASH_KEY then
            hasData = true
            break
        end
    end
    if not hasData then
        rawset(rawProfile, "_defaultsVersion", 3)
        if stampHash then
            rawset(rawProfile, PROFILE_SHIPPED_DEFAULTS_HASH_KEY, stampHash)
        end
        return
    end

    if currentVersion >= 2 then
        local rawGF = rawget(rawProfile, "quiGroupFrames")
        if type(rawGF) == "table" and rawget(rawGF, "enabled") == nil then
            rawset(rawGF, "enabled", true)
        end
    end

    PinTrackedDefaults(rawProfile, fallbackShadow)

    rawset(rawProfile, "_defaultsVersion", 3)
    if stampHash then
        rawset(rawProfile, PROFILE_SHIPPED_DEFAULTS_HASH_KEY, stampHash)
    end
end

function StampOldDefaults(db, fallbackShadow, stampHash)
    if not db then return end

    local profiles = db.sv and db.sv.profiles
    if type(profiles) == "table" then
        for _, rawProfile in pairs(profiles) do
            StampOldDefaultsOnRawProfile(rawProfile, fallbackShadow, stampHash)
        end
        return
    end

    StampOldDefaultsOnRawProfile(db.profile, fallbackShadow, stampHash)
end

local function ReseedStarterFlaggedProfiles(db)
    if not db or not db.sv or type(db.sv.profiles) ~= "table" then return end
    if not ns.ApplyNewProfileSeed then return end
    local activeKey = db.keys and db.keys.profile
    local materializedProfile = rawget(db, "profile")
    local hasDefaults = type(db.defaults) == "table" and type(db.defaults.profile) == "table"
    for profileKey, rawProfile in pairs(db.sv.profiles) do
        if type(rawProfile) == "table" and rawget(rawProfile, "_needsStarterReseed") then
            ns.ApplyNewProfileSeed(rawProfile)
            rawset(rawProfile, "_needsStarterReseed", nil)
            if materializedProfile == rawProfile and activeKey == profileKey
                and hasDefaults and getmetatable(db) then
                -- Re-materialize AceDB defaults in place without firing OnNewProfile
                -- so wiped branches and valid pins see full profile defaults.
                rawset(db, "profile", nil)
                local _ = db.profile
            end
        end
    end
end

ns.Compatibility.ReseedStarterFlaggedProfiles = ReseedStarterFlaggedProfiles

function QUI:BackwardsCompat()
    local skipTierPass = ns._startupTierPassDone
    local preserveStartupSkip = ns._preserveStartupTierPass
    local callerDeferredPins = ns._deferPinApply
    ns._startupTierPassDone = nil
    if not preserveStartupSkip then
        ns._startupEnablePending = nil
    end
    if preserveStartupSkip and skipTierPass then
        ns._startupTierPassDone = true
    end

    if not skipTierPass and self.db then
        RunShippedDefaultsMaintenance(self.db)
    end

    local ranMigrations = false
    if not skipTierPass and ns.Migrations and ns.Migrations.Run then
        -- Always defer pin application until after ReseedStarterFlaggedProfiles
        -- so below-floor starter reseeds never overwrite applied pins.
        ns._deferPinApply = true
        ns.Migrations.Run(self.db)
        ns._deferPinApply = callerDeferredPins
        ranMigrations = true
        if preserveStartupSkip then
            -- Retry during a pre-OnEnable OnProfileChanged succeeded: stamp the
            -- startup latch so the upcoming QUI:OnEnable() does not repeat it.
            ns._startupTierPassDone = true
        end
    end

    ReseedStarterFlaggedProfiles(self.db)

    if ranMigrations and not callerDeferredPins then
        local pins = ns.Settings and ns.Settings.Pins
        if pins then
            if type(pins.PrepareActiveProfileForApply) == "function" then
                pins:PrepareActiveProfileForApply(self.db)
            end
            if (ns._deferredStartupPinsNeeded or ns._activeProfilePinsPending)
                and type(pins.ApplyProfileFeaturePins) == "function" then
                pins:ApplyProfileFeaturePins(self.db)
            end
            if type(pins.ApplyAllForDB) == "function" then
                pins:ApplyAllForDB(self.db)
            end
        end
        ns._deferredStartupPinsNeeded = nil
        ns._activeProfilePinsPending = nil
    end

    if not self.db.global then
        self:DebugPrint("DB Global not found")
        self.db.global = {
            isDone = false,
            lastVersion = 0,
            imports = {}
        }
    end

    if not self.db.global.lastVersion then
        self.db.global.lastVersion = 0
    end
    if not self.db.global.imports then
        self.db.global.imports = {}
    end

    if not self.db.global.specTrackerSpells then
        self.db.global.specTrackerSpells = {}
    end

    if self.db.char then
        if not self.db.char.debug then
            self.db.char.debug = { reload = false }
        end

        if self.db.char.lastVersion and not self.db.global.lastVersion then
            self:DebugPrint("Last version found in char profile, but not global.")
            self.db.global.lastVersion = self.db.char.lastVersion
            self.db.char.lastVersion = nil
        end
    end

    if self.db and self.db.sv and type(self.db.sv.chars) == "table" then
        for _, rawChar in pairs(self.db.sv.chars) do
            if type(rawChar) == "table" then
                rawset(rawChar, "devOptionsV2", nil)
            end
        end
    elseif self.db and self.db.char then
        self.db.char.devOptionsV2 = nil
    end
end
