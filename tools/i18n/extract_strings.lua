-- QUI i18n key extractor.
--   lua5.1 tools/i18n/extract_strings.lua   -> regenerate core/locale/enUS.lua
--                                              and core/locale/options/enUS.lua
--   loadfile(...)() returns a module table for unit tests.
local M = {}
local loadString = loadstring or load

-- Find OUR locale keys in a source string: explicit `ns.L["..."]` ONLY.
-- The bareword name `L` is heavily overloaded in this codebase (`local L = MakeLayout(...)`,
-- `local L = {}`, etc.), so localization deliberately uses the fully-qualified `ns.L[...]`.
-- Ignores `ns.L[var]` (dynamic) and any foreign `Foo.L["..."]` / bareword `L["..."]`.
local function decodeLiteral(quote, body)
    local chunk, err = loadString("return " .. quote .. body .. quote)
    if not chunk then
        error("invalid ns.L string literal: " .. tostring(err))
    end
    local ok, value = pcall(chunk)
    if not ok then
        error("invalid ns.L string literal: " .. tostring(value))
    end
    return value
end

function M.collectKeys(src)
    local keys = {}
    for quote, body in src:gmatch("ns%.L%[%s*([\"'])(.-)%1%s*%]") do
        keys[decodeLiteral(quote, body)] = true
    end
    return keys
end

local function readLongBracket(src, pos)
    local eq = src:match("^%[(=*)%[", pos)
    if not eq then
        return nil
    end
    local closeSeq = "]" .. eq .. "]"
    local _, closeEnd = src:find(closeSeq, pos + #eq + 2, true)
    return closeEnd or #src
end

-- Collect all single/double-quoted string literals from a Lua source file,
-- skipping comments and long-bracket strings. Used as a dynamic-key safety net:
-- if an extracted key also appears as a literal in a non-Options runtime file
-- (e.g. `label = "Minimap Button Drawer"` passed to `ns.L[def.label]`), it is
-- promoted to the runtime bucket so it resolves before QUI_Options loads.
function M.collectStringLiterals(src)
    local literals = {}
    local i, len = 1, #src
    while i <= len do
        local pos = src:find("[\"'%-%[]", i)
        if not pos then break end
        local ch = src:sub(pos, pos)
        if ch == "-" then
            if src:sub(pos + 1, pos + 1) == "-" then
                local closeEnd = readLongBracket(src, pos + 2)
                if closeEnd then
                    i = closeEnd + 1
                else
                    local nl = src:find("\n", pos + 2, true)
                    i = nl and (nl + 1) or (len + 1)
                end
            else
                i = pos + 1
            end
        elseif ch == "[" then
            local closeEnd = readLongBracket(src, pos)
            i = closeEnd and (closeEnd + 1) or (pos + 1)
        else
            local quote = ch
            local scanPat = (quote == '"') and '[\\"\r\n]' or "[\\'\r\n]"
            local j = pos + 1
            local closed = false
            while j <= len do
                local hit = src:find(scanPat, j)
                if not hit then
                    j = len + 1
                    break
                end
                local c = src:sub(hit, hit)
                if c == "\\" then
                    j = hit + 2
                elseif c == quote then
                    closed = true
                    j = hit
                    break
                else
                    j = hit + 1
                    break
                end
            end
            if closed then
                local raw = src:sub(pos + 1, j - 1)
                if not raw:find("\\", 1, true) then
                    literals[raw] = true
                else
                    local ok, value = pcall(decodeLiteral, quote, raw)
                    if ok and type(value) == "string" then
                        literals[value] = true
                    end
                end
                i = j + 1
            else
                i = j
            end
        end
    end
    return literals
end

local function normalizeRepoPath(tocDir, entry)
    local norm = entry:gsub("\\", "/")
    local combined = (tocDir ~= "" and (tocDir .. "/" .. norm)) or norm
    local parts = {}
    for seg in combined:gmatch("[^/]+") do
        if seg == ".." then
            if #parts > 0 then
                parts[#parts] = nil
            end
        elseif seg ~= "." and seg ~= "" then
            parts[#parts + 1] = seg
        end
    end
    if parts[1] == "QUI" then
        table.remove(parts, 1)
    end
    return table.concat(parts, "/")
end

function M.parseTocFiles(tocPath)
    local fh = assert(io.open(tocPath, "r"), "missing TOC: " .. tostring(tocPath))
    local content = fh:read("*a")
    fh:close()
    local tocDir = tocPath:match("^(.*)/[^/]+$") or ""
    local files = {}
    for line in (content .. "\n"):gmatch("(.-)\r?\n") do
        if not line:match("^%s*#") then
            local path = line:match("^%s*(%S+%.lua)%s*%[%w+%]%s*$")
                or line:match("^%s*(%S+%.lua)%s*$")
            if path then
                files[normalizeRepoPath(tocDir, path)] = true
            end
        end
    end
    return files
end

-- Partition all extracted keys into two disjoint sorted arrays:
--   runtimeKeys: keys used in any non-Options file (or referenced via a string
--                literal in a non-Options file, guarding dynamic ns.L[var] calls)
--   optionsKeys: keys used EXCLUSIVELY inside QUI_Options-loaded files
function M.classifyKeys(fileSources, optionsFiles)
    local all = {}
    local runtimeSet = {}

    for path, src in pairs(fileSources) do
        local isOptions = optionsFiles and optionsFiles[path] == true
        for k in pairs(M.collectKeys(src)) do
            all[k] = true
            if not isOptions then
                runtimeSet[k] = true
            end
        end
    end

    -- Dynamic-key safety net: promote any extracted key that also appears as a
    -- string literal in a non-Options file (e.g. LayoutMode labels/groups,
    -- consumable metadata) into the runtime bucket.
    for path, src in pairs(fileSources) do
        if not (optionsFiles and optionsFiles[path]) then
            for lit in pairs(M.collectStringLiterals(src)) do
                if all[lit] then
                    runtimeSet[lit] = true
                end
            end
        end
    end

    local runtime, options = {}, {}
    for k in pairs(all) do
        if runtimeSet[k] then
            runtime[#runtime + 1] = k
        else
            options[#options + 1] = k
        end
    end
    table.sort(runtime)
    table.sort(options)
    return runtime, options
end

local function escapeLuaString(s)
    local out = s:gsub("\\", "\\\\")
                 :gsub('"', '\\"')
                 :gsub("\n", "\\n")
                 :gsub("\r", "\\r")
                 :gsub("\t", "\\t")
                 :gsub("[%z\1-\31]", function(c)
                     return ("\\%03d"):format(c:byte())
                 end)
    assert(not out:find("]==]", 1, true), "locale key contains long-bracket delimiter ]==]")
    return out
end

-- Render a self-gated, long-bracket packed enUS key array chunk.
-- On enUS/enGB clients (without a selectedLocale override), the chunk returns
-- immediately without calling loadstring or allocating any key table.
-- Packing into `[==[...]==]` reduces login/load lexing to a single string token.
function M.formatEnUS(sortedKeys, chunkPath, targetField)
    local field = targetField or "keys"
    local out = {
        'local want = (QUIDB and QUIDB.global and QUIDB.global.selectedLocale) or (GetLocale and GetLocale())',
        'if want == "enUS" or want == "enGB" then return end',
        'local ADDON_NAME, ns = ...',
        '-- GENERATED by tools/i18n/extract_strings.lua - do not edit by hand.',
    }
    if field == "keys" then
        out[#out + 1] = 'ns.LocaleData = ns.LocaleData or {}'
        out[#out + 1] = 'ns.LocaleData.keys = assert(loadstring("return " .. [==['
    else
        out[#out + 1] = 'local data = ns.LocaleData'
        out[#out + 1] = 'if not data then'
        out[#out + 1] = '    data = {}'
        out[#out + 1] = '    ns.LocaleData = data'
        out[#out + 1] = 'end'
        out[#out + 1] = ('data.%s = assert(loadstring("return " .. [==['):format(field)
    end
    out[#out + 1] = '{'
    for _, k in ipairs(sortedKeys) do
        out[#out + 1] = ('    "%s",'):format(escapeLuaString(k))
    end
    out[#out + 1] = '}'
    out[#out + 1] = (']==], "@%s"))()\n'):format(chunkPath)
    return table.concat(out, "\n")
end

-- Run as a script (deterministic guard via arg[0]); skipped when loadfile()'d in tests.
if arg and arg[0] and arg[0]:match("extract_strings%.lua$") then
    local optionsFiles = M.parseTocFiles("QUI_Options/QUI_Options.toc")
    local handle = io.popen("git ls-files '*.lua'")
    local fileSources = {}
    for path in handle:lines() do
        if not path:match("^libs/") and not path:match("^tools/")
           and not path:match("^tests/") and not path:match("^core/locale/")
           and not path:match("^meta/") and not path:match("search_cache%.lua$") then
            local f = io.open(path, "r")
            if f then
                fileSources[path] = f:read("*a")
                f:close()
            end
        end
    end
    handle:close()

    local runtime, options = M.classifyKeys(fileSources, optionsFiles)

    -- Two ordered key arrays (disjoint partition):
    --   core/locale/enUS.lua          -> runtime keys loaded at login (QUI.toc)
    --   core/locale/options/enUS.lua  -> options-only keys loaded on demand (QUI_Options.toc)
    --
    -- The `-- keyset: <hex>` fingerprint of each array is stamped afterwards by
    -- tools/i18n/stamp_enus_keyset.py; Lua 5.1 here has no SHA-256, and
    -- keyset_checksum() must have exactly one implementation.
    local runtimePath = "core/locale/enUS.lua"
    local optionsPath = "core/locale/options/enUS.lua"

    -- Render both files completely in memory BEFORE opening either destination
    -- so any formatting assertion (e.g. a key containing `]==]`) never leaves
    -- an existing enUS.lua file truncated.
    local runtimeBody = M.formatEnUS(runtime, runtimePath, "keys")
    local optionsBody = M.formatEnUS(options, optionsPath, "optionsKeys")

    os.execute("mkdir -p core/locale/options")

    local targets = {
        { path = runtimePath, body = runtimeBody },
        { path = optionsPath, body = optionsBody },
    }
    local tempFiles = {}
    local preservedBackups = {}
    local function cleanupTemps()
        for i = 1, #tempFiles do
            local p = tempFiles[i]
            if not preservedBackups[p] then
                os.remove(p)
            end
        end
    end

    -- Stage both files to temporary paths first
    for i = 1, #targets do
        local t = targets[i]
        t.tmp = t.path .. ".write-tmp"
        tempFiles[#tempFiles + 1] = t.tmp
        local fh, oerr = io.open(t.tmp, "w")
        if not fh then
            cleanupTemps()
            error(("failed to open %s: %s"):format(t.tmp, tostring(oerr)))
        end
        local okW, werr = fh:write(t.body)
        local okC, cerr = fh:close()
        if not okW or not okC then
            cleanupTemps()
            error(("failed to write %s: %s"):format(t.tmp, tostring(werr or cerr)))
        end
    end

    -- Backup existing destinations before publishing so a partial rename failure rolls back.
    -- Distinguish truly absent files (ENOENT) from permission/read errors so an unreadable
    -- existing file is never mistaken for absent and deleted on rollback, and allocate a
    -- unique backup path so retries never overwrite an earlier preserved recovery backup.
    local function isMissingOpenError(err, code)
        return (code == 2) or (type(err) == "string" and err:find("No such file", 1, true) ~= nil)
    end
    local function isExistingCollisionError(err, code)
        -- EACCES=13, EPERM=1, EISDIR=21: existing unreadable entry or directory at candidate path
        if code == 13 or code == 1 or code == 21 then return true end
        if type(err) == "string" then
            if err:find("Permission denied", 1, true)
                or err:find("Is a directory", 1, true)
                or err:find("Operation not permitted", 1, true) then
                return true
            end
        end
        return false
    end
    local MAX_BACKUP_PROBES = 1000
    local function allocUniqueBackupPath(basePath)
        for seq = 0, MAX_BACKUP_PROBES - 1 do
            local cand = (seq == 0) and (basePath .. ".write-bak") or (basePath .. ".write-bak." .. seq)
            local probe, perr, pcode = io.open(cand, "rb")
            if probe then
                probe:close()
            elseif isMissingOpenError(perr, pcode) then
                return cand
            elseif not isExistingCollisionError(perr, pcode) then
                cleanupTemps()
                error(("failed to probe backup path %s: %s"):format(cand, tostring(perr)))
            end
        end
        cleanupTemps()
        error(("exhausted %d backup candidate names for %s"):format(MAX_BACKUP_PROBES, basePath))
    end

    for i = 1, #targets do
        local t = targets[i]
        local src, serr, scode = io.open(t.path, "rb")
        if src then
            local orig, rerr = src:read("*a")
            local okClose, cerr = src:close()
            if orig == nil or not okClose then
                cleanupTemps()
                error(("failed to read backup source %s: %s"):format(t.path, tostring(rerr or cerr)))
            end
            t.bak = allocUniqueBackupPath(t.path)
            tempFiles[#tempFiles + 1] = t.bak
            local bfh, berr = io.open(t.bak, "wb")
            if not bfh then
                cleanupTemps()
                error(("failed to open backup %s: %s"):format(t.bak, tostring(berr)))
            end
            local okB, bwerr = bfh:write(orig)
            local okBC, bcerr = bfh:close()
            if not okB or not okBC then
                cleanupTemps()
                error(("failed to write backup %s: %s"):format(t.bak, tostring(bwerr or bcerr)))
            end
        elseif not isMissingOpenError(serr, scode) then
            cleanupTemps()
            error(("failed to open existing destination %s for backup: %s"):format(t.path, tostring(serr)))
        end
    end

    local replaced = {}
    for i = 1, #targets do
        local t = targets[i]
        local okR, rerr = os.rename(t.tmp, t.path)
        if not okR then
            local rbErrors = {}
            local anyPreserved = false
            for j = #replaced, 1, -1 do
                local rt = replaced[j]
                if rt.bak then
                    local okRB, rbErr = os.rename(rt.bak, rt.path)
                    if not okRB then
                        preservedBackups[rt.bak] = true
                        anyPreserved = true
                        rbErrors[#rbErrors + 1] = ("restore %s from %s: %s"):format(
                            rt.path, rt.bak, tostring(rbErr))
                    end
                else
                    local okRM, rmErr = os.remove(rt.path)
                    if not okRM then
                        rbErrors[#rbErrors + 1] = ("remove %s: %s"):format(
                            rt.path, tostring(rmErr))
                    end
                end
            end
            cleanupTemps()
            if #rbErrors > 0 then
                local suffix = anyPreserved and " (recovery backup(s) preserved)" or ""
                error(("failed to rename %s -> %s: %s; rollback also failed%s: %s"):format(
                    t.tmp, t.path, tostring(rerr), suffix, table.concat(rbErrors, "; ")))
            end
            error(("failed to rename %s -> %s: %s"):format(t.tmp, t.path, tostring(rerr)))
        end
        replaced[#replaced + 1] = t
    end
    cleanupTemps()

    io.stderr:write(("extracted %d keys (%d runtime, %d options)\n"):format(
        #runtime + #options, #runtime, #options))
end

return M
