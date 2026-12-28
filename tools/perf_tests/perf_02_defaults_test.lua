-- tools/perf_tests/perf_02_defaults_test.lua
-- Regression and performance verification for Perf Optimization #02:
--   1. Deterministic defaults fingerprint constant matches core/defaults.lua
--   2. Compact SavedVariables storage & legacy _shippedProfileDefaults migration
--   3. O(P) fast path with zero PinDefaultsRecursive / DeepEqual / decode on repeat logins
--   4. Default-pinning preservation on addon update (leaf change + updated fingerprint)
--   5. New / imported / legacy profile handling without unnecessary global re-decode
--   6. Corrupt blob resilience
--   7. Single pins:ApplyAllForDB execution in QUICore:OnInitialize and OnProfileChanged
--   8. MigLog short-circuit when QUI_MIGRATION_DEBUG is off
--
-- Run: lua tools/perf_tests/perf_02_defaults_test.lua

local env = dofile("tools/_addon_env.lua")
local ns = env.LoadCore()
local Compatibility = ns.Compatibility
local Migrations = ns.Migrations

local failures = 0
local function check(name, ok, detail)
    if ok then
        print(("  ok  %s"):format(name))
    else
        failures = failures + 1
        print(("FAIL  %s  %s"):format(name, detail or ""))
    end
end

----------------------------------------------------------------------------
-- 1. Fingerprint constant, determinism, order-independence, sensitivity
----------------------------------------------------------------------------
local computed = Compatibility.ComputeDefaultsFingerprint(ns.defaults.profile)
check("ns.DEFAULTS_FINGERPRINT matches computed defaults.profile hash",
    type(ns.DEFAULTS_FINGERPRINT) == "string" and ns.DEFAULTS_FINGERPRINT == computed,
    ("expected %s, got %s"):format(tostring(computed), tostring(ns.DEFAULTS_FINGERPRINT)))

do
    local t1 = { a = 1, b = "two", c = { x = true, y = false, z = -3.5 } }
    local t2 = { c = { z = -3.5, y = false, x = true }, b = "two", a = 1 }
    check("fingerprint is order-independent",
        Compatibility.ComputeDefaultsFingerprint(t1) == Compatibility.ComputeDefaultsFingerprint(t2))

    local tStr = { a = "1" }
    local tNum = { a = 1 }
    local tBool = { a = true }
    local tTbl = { a = {} }
    local hStr = Compatibility.ComputeDefaultsFingerprint(tStr)
    local hNum = Compatibility.ComputeDefaultsFingerprint(tNum)
    local hBool = Compatibility.ComputeDefaultsFingerprint(tBool)
    local hTbl = Compatibility.ComputeDefaultsFingerprint(tTbl)
    check("fingerprint distinguishes value types",
        hStr ~= hNum and hStr ~= hBool and hStr ~= hTbl
            and hNum ~= hBool and hNum ~= hTbl and hBool ~= hTbl)

    local edge = { nan = 0 / 0, posInf = 1 / 0, negInf = -1 / 0, zero = 0, negZero = -0 }
    local edgeHash = Compatibility.ComputeDefaultsFingerprint(edge)
    check("fingerprint handles NaN/Inf cleanly",
        type(edgeHash) == "string" and #edgeHash == 16 and not edgeHash:find("nan", 1, true))

    -- Non-linear key-value binding: swapping values across keys MUST change fingerprint
    check("fingerprint distinguishes swapped numeric keys",
        Compatibility.ComputeDefaultsFingerprint({ a = 1, b = 2 })
            ~= Compatibility.ComputeDefaultsFingerprint({ a = 2, b = 1 }))
    check("fingerprint distinguishes swapped color channels",
        Compatibility.ComputeDefaultsFingerprint({ 1, 0, 0 })
            ~= Compatibility.ComputeDefaultsFingerprint({ 0, 0, 1 }))
    check("fingerprint distinguishes swapped booleans",
        Compatibility.ComputeDefaultsFingerprint({ showA = true, showB = false })
            ~= Compatibility.ComputeDefaultsFingerprint({ showA = false, showB = true }))
    check("fingerprint distinguishes swapped sibling subtables",
        Compatibility.ComputeDefaultsFingerprint({ left = { x = 1 }, right = { x = 2 } })
            ~= Compatibility.ComputeDefaultsFingerprint({ left = { x = 2 }, right = { x = 1 } }))
    check("fingerprint preserves full fractional double precision (0.5 vs 0.5000001)",
        Compatibility.ComputeDefaultsFingerprint({ v = 0.5 })
            ~= Compatibility.ComputeDefaultsFingerprint({ v = 0.5000001 }))

    -- Real defaults swap test (gameMenuFontSize <-> statusTrackingBarsBarTextFontSize)
    local origGM = ns.defaults.profile.general and ns.defaults.profile.general.gameMenuFontSize
    local origST = ns.defaults.profile.general and ns.defaults.profile.general.statusTrackingBarsBarTextFontSize
    if origGM ~= nil and origST ~= nil and origGM ~= origST then
        ns.defaults.profile.general.gameMenuFontSize = origST
        ns.defaults.profile.general.statusTrackingBarsBarTextFontSize = origGM
        local swappedHash = Compatibility.ComputeDefaultsFingerprint(ns.defaults.profile)
        ns.defaults.profile.general.gameMenuFontSize = origGM
        ns.defaults.profile.general.statusTrackingBarsBarTextFontSize = origST
        check("fingerprint catches swapping two real defaults leaves", swappedHash ~= computed)
    end

    local savedVer = _G.QUI.versionString
    _G.QUI.versionString = "5.5.8-beta1"
    local fpA = Compatibility.GetCurrentDefaultsFingerprint()
    _G.QUI.versionString = "5.5.9-beta1"
    local fpB = Compatibility.GetCurrentDefaultsFingerprint()
    _G.QUI.versionString = savedVer
    check("GetCurrentDefaultsFingerprint incorporates QUI.versionString",
        fpA ~= fpB and fpA:find("5.5.8-beta1:", 1, true) == 1)
end

----------------------------------------------------------------------------
-- 2. Legacy uncompressed _shippedProfileDefaults migration to compact blob
----------------------------------------------------------------------------
do
    local savedFingerprint = ns.DEFAULTS_FINGERPRINT
    ns.defaults.profile.__perf02Legacy = { alpha = 2, label = "new" }
    ns.DEFAULTS_FINGERPRINT = Compatibility.ComputeDefaultsFingerprint(ns.defaults.profile)

    local db = {
        global = {
            _shippedProfileDefaults = {
                __perf02Legacy = { alpha = 1, label = "old" },
            },
        },
        sv = {
            profiles = {
                Default = {
                    _defaultsVersion = 3,
                    __perf02Legacy = {},
                },
                Alt = {
                    _defaultsVersion = 3,
                    __perf02Legacy = { alpha = 99 },
                },
            },
        },
    }

    Compatibility.ResetStats()
    Compatibility.RunShippedDefaultsMaintenance(db, { compact = true })

    check("legacy upgrade pins old default into Default profile",
        rawget(db.sv.profiles.Default.__perf02Legacy, "alpha") == 1
            and rawget(db.sv.profiles.Default.__perf02Legacy, "label") == "old")
    check("legacy upgrade preserves user custom value while pinning missing leaf",
        rawget(db.sv.profiles.Alt.__perf02Legacy, "alpha") == 99
            and rawget(db.sv.profiles.Alt.__perf02Legacy, "label") == "old")
    check("legacy uncompressed table removed after compact migration",
        db.global._shippedProfileDefaults == nil)
    check("compact blob written with QSD3 prefix and small size",
        type(db.global._shippedProfileDefaultsBlob) == "string"
            and db.global._shippedProfileDefaultsBlob:sub(1, 5) == "QSD3:"
            and #db.global._shippedProfileDefaultsBlob < 40000,
        "blob size=" .. tostring(db.global._shippedProfileDefaultsBlob and #db.global._shippedProfileDefaultsBlob))
    check("fingerprint hash stored in global",
        db.global._shippedProfileDefaultsHash == Compatibility.GetCurrentDefaultsFingerprint())

    ------------------------------------------------------------------------
    -- 3. Simulated fresh login (new db.global table) hits O(P) fast path
    ------------------------------------------------------------------------
    local reloadedDB = {
        global = {
            _shippedProfileDefaultsBlob = db.global._shippedProfileDefaultsBlob,
            _shippedProfileDefaultsHash = db.global._shippedProfileDefaultsHash,
        },
        sv = {
            profiles = {
                Default = {
                    _defaultsVersion = 3,
                    _shippedDefaultsHash = db.global._shippedProfileDefaultsHash,
                    __perf02Legacy = { alpha = 1, label = "old" },
                },
                Alt = {
                    _defaultsVersion = 3,
                    _shippedDefaultsHash = db.global._shippedProfileDefaultsHash,
                    __perf02Legacy = { alpha = 99, label = "old" },
                },
            },
        },
    }

    Compatibility.ResetStats()
    Compatibility.RunShippedDefaultsMaintenance(reloadedDB, { compact = true })
    -- Auto-detected compact mode without explicit opts (as called from BackwardsCompat)
    Compatibility.RunShippedDefaultsMaintenance(reloadedDB)

    local s = Compatibility._stats
    check("compact repeat logins hit fast path twice", s.fastPathHits == 2, "hits=" .. tostring(s.fastPathHits))
    check("compact repeat logins do 0 PinDefaultsRecursive calls", s.pinRecursiveCalls == 0,
        "pin=" .. tostring(s.pinRecursiveCalls))
    check("compact repeat logins do 0 DeepEqual calls", s.deepEqualCalls == 0,
        "eq=" .. tostring(s.deepEqualCalls))
    check("compact repeat logins do 0 blob decodes/encodes", s.blobDecodes == 0 and s.blobEncodes == 0,
        ("dec=%d enc=%d"):format(s.blobDecodes, s.blobEncodes))
    check("compact repeat logins do 0 snapshot writes", s.snapshotWrites == 0)

    ------------------------------------------------------------------------
    -- 4. Addon update (leaf changed + updated fingerprint) pins old default
    ------------------------------------------------------------------------
    ns.defaults.profile.__perf02Legacy.alpha = 3
    ns.DEFAULTS_FINGERPRINT = Compatibility.ComputeDefaultsFingerprint(ns.defaults.profile)

    -- Profile "FreshAtV2" had relied on alpha==2 implicitly (absent in raw table)
    reloadedDB.sv.profiles.FreshAtV2 = { _defaultsVersion = 3, __perf02Legacy = {} }

    Compatibility.ResetStats()
    Compatibility.RunShippedDefaultsMaintenance(reloadedDB, { compact = true })
    s = Compatibility._stats

    check("addon update pins previous shipped default from compact blob",
        rawget(reloadedDB.sv.profiles.FreshAtV2.__perf02Legacy, "alpha") == 2)
    check("addon update decodes blob exactly once across all profiles", s.blobDecodes == 1,
        "dec=" .. tostring(s.blobDecodes))
    check("addon update re-encodes blob exactly once", s.blobEncodes == 1 and s.snapshotWrites == 1,
        ("enc=%d writes=%d"):format(s.blobEncodes, s.snapshotWrites))
    check("addon update refreshes global hash and keeps legacy table nil",
        reloadedDB.global._shippedProfileDefaultsHash == Compatibility.GetCurrentDefaultsFingerprint()
            and reloadedDB.global._shippedProfileDefaults == nil)

    -- Next login after update hits fast path again
    Compatibility.ResetStats()
    Compatibility.RunShippedDefaultsMaintenance(reloadedDB, { compact = true })
    s = Compatibility._stats
    check("post-update repeat login hits fast path with zero work",
        s.fastPathHits == 1 and s.pinRecursiveCalls == 0 and s.deepEqualCalls == 0 and s.blobDecodes == 0)

    ------------------------------------------------------------------------
    -- 5. New / legacy profile added on same QUI version avoids blob decode
    ------------------------------------------------------------------------
    reloadedDB.sv.profiles.OldV2 = {
        _defaultsVersion = 2,
        quiGroupFrames = {},
    }
    reloadedDB.sv.profiles.ImportedLegacy = {
        _defaultsVersion = 3,
        _shippedDefaults = { __perf02Legacy = { alpha = 77 } },
        __perf02Legacy = {},
    }

    Compatibility.ResetStats()
    Compatibility.RunShippedDefaultsMaintenance(reloadedDB)
    s = Compatibility._stats

    check("same-version new/legacy profiles avoid decoding or re-encoding global blob",
        s.blobDecodes == 0 and s.blobEncodes == 0 and s.snapshotWrites == 0,
        ("dec=%d enc=%d writes=%d"):format(s.blobDecodes, s.blobEncodes, s.snapshotWrites))
    check("v2 profile stamped with quiGroupFrames.enabled and _defaultsVersion=3",
        rawget(reloadedDB.sv.profiles.OldV2.quiGroupFrames, "enabled") == true
            and reloadedDB.sv.profiles.OldV2._defaultsVersion == 3)
    check("imported legacy _shippedDefaults pinned and pruned",
        rawget(reloadedDB.sv.profiles.ImportedLegacy.__perf02Legacy, "alpha") == 77
            and reloadedDB.sv.profiles.ImportedLegacy._shippedDefaults == nil)

    -- Subsequent call returns to fast path
    Compatibility.ResetStats()
    Compatibility.RunShippedDefaultsMaintenance(reloadedDB)
    check("after stamping new profiles, next call hits fast path",
        Compatibility._stats.fastPathHits == 1 and Compatibility._stats.pinRecursiveCalls == 0)

    ------------------------------------------------------------------------
    -- 6. Corrupt blob & integrity tampering heal cleanly without pinning bogus data
    ------------------------------------------------------------------------
    local corruptDB = {
        global = {
            _shippedProfileDefaultsBlob = "QSD2:0000000000000000:!!!corrupted!!!",
            _shippedProfileDefaultsHash = "stale-hash",
        },
        sv = {
            profiles = { Default = { _defaultsVersion = 3 } },
        },
    }
    Compatibility.RunShippedDefaultsMaintenance(corruptDB, { compact = true })
    check("corrupt blob heals without error",
        type(corruptDB.global._shippedProfileDefaultsBlob) == "string"
            and corruptDB.global._shippedProfileDefaultsBlob ~= "QSD2:0000000000000000:!!!corrupted!!!"
            and corruptDB.global._shippedProfileDefaultsHash == Compatibility.GetCurrentDefaultsFingerprint())

    -- Malformed blob with matching hash MUST NOT pass the fast path
    local bogusFastDB = {
        global = {
            _shippedProfileDefaultsBlob = "not-a-valid-blob",
            _shippedProfileDefaultsHash = Compatibility.GetCurrentDefaultsFingerprint(),
        },
        sv = {
            profiles = {
                Default = {
                    _defaultsVersion = 3,
                    _shippedDefaultsHash = Compatibility.GetCurrentDefaultsFingerprint(),
                },
            },
        },
    }
    Compatibility.ResetStats()
    Compatibility.RunShippedDefaultsMaintenance(bogusFastDB, { compact = true })
    check("malformed blob with matching hash bypasses fast path and self-heals",
        Compatibility._stats.fastPathHits == 0
            and bogusFastDB.global._shippedProfileDefaultsBlob:sub(1, 5) == "QSD3:")

    -- Truncated QSD3 blob with matching header prefix MUST bypass fast path and self-heal
    local validBlob = corruptDB.global._shippedProfileDefaultsBlob
    local truncDB = {
        global = {
            _shippedProfileDefaultsBlob = validBlob:sub(1, 30),
            _shippedProfileDefaultsHash = Compatibility.GetCurrentDefaultsFingerprint(),
        },
        sv = {
            profiles = {
                Default = {
                    _defaultsVersion = 3,
                    _shippedDefaultsHash = Compatibility.GetCurrentDefaultsFingerprint(),
                },
            },
        },
    }
    Compatibility.ResetStats()
    Compatibility.RunShippedDefaultsMaintenance(truncDB, { compact = true })
    check("truncated compact blob bypasses fast path and self-heals",
        Compatibility._stats.fastPathHits == 0
            and truncDB.global._shippedProfileDefaultsBlob == validBlob)

    -- Checksum mismatch inside valid deflated payload MUST NOT pin mutated data
    local payloadAfterLen = validBlob:match("^QSD3:%x+:(%d+:.+)$")
    local tamperedBlob = "QSD3:0000000000000000:" .. payloadAfterLen
    local tamperDB = {
        global = {
            _shippedProfileDefaultsBlob = tamperedBlob,
            _shippedProfileDefaultsHash = "stale-hash",
        },
        sv = {
            profiles = { Default = { _defaultsVersion = 3, __perf02Legacy = {} } },
        },
    }
    ns.defaults.profile.__perf02Legacy.alpha = 999
    ns.DEFAULTS_FINGERPRINT = Compatibility.ComputeDefaultsFingerprint(ns.defaults.profile)
    Compatibility.RunShippedDefaultsMaintenance(tamperDB, { compact = true })
    check("checksum-mismatched blob is rejected and pins nothing bogus",
        rawget(tamperDB.sv.profiles.Default.__perf02Legacy, "alpha") == nil
            and tamperDB.global._shippedProfileDefaultsHash == Compatibility.GetCurrentDefaultsFingerprint())

    -- 6b. Missing codecs MUST preserve existing compact blob AND per-profile _shippedDefaults
    local savedBlobBeforeMissing = reloadedDB.global._shippedProfileDefaultsBlob
    local savedHashBeforeMissing = reloadedDB.global._shippedProfileDefaultsHash
    ns.defaults.profile.__perf02Legacy.alpha = 4
    ns.DEFAULTS_FINGERPRINT = Compatibility.ComputeDefaultsFingerprint(ns.defaults.profile)
    local savedLibStubCodec = _G.LibStub
    _G.LibStub = function() return nil end
    reloadedDB.sv.profiles.WaitForCodec = { _defaultsVersion = 3, __perf02Legacy = {} }
    reloadedDB.sv.profiles.ImportedDuringMissingCodec = {
        _defaultsVersion = 3,
        _shippedDefaults = { __perf02Legacy = { alpha = 4 } },
        __perf02Legacy = {},
    }
    Compatibility.RunShippedDefaultsMaintenance(reloadedDB, { compact = true })
    check("missing codecs preserve existing compact blob, hash, and per-profile _shippedDefaults untouched",
        reloadedDB.global._shippedProfileDefaultsBlob == savedBlobBeforeMissing
            and reloadedDB.global._shippedProfileDefaultsHash == savedHashBeforeMissing
            and type(rawget(reloadedDB.sv.profiles.ImportedDuringMissingCodec, "_shippedDefaults")) == "table"
            and rawget(reloadedDB.sv.profiles.WaitForCodec.__perf02Legacy, "alpha") == nil)
    _G.LibStub = savedLibStubCodec
    Compatibility.RunShippedDefaultsMaintenance(reloadedDB, { compact = true })
    check("restored codecs decode preserved blob and pin previous default (3) while keeping imported profile intact",
        rawget(reloadedDB.sv.profiles.WaitForCodec.__perf02Legacy, "alpha") == 3
            and rawget(reloadedDB.sv.profiles.ImportedDuringMissingCodec.__perf02Legacy, "alpha") == nil
            and rawget(reloadedDB.sv.profiles.ImportedDuringMissingCodec, "_shippedDefaults") == nil
            and reloadedDB.global._shippedProfileDefaultsHash == Compatibility.GetCurrentDefaultsFingerprint())

    -- 6c. Stable <-> Beta round-trip (downgrade to older QUI whose AceDB logout strips old default):
    -- Legacy _shippedProfileDefaults only coexists with a compact blob when an older build ran AFTER
    -- our build. Re-upgrading MUST re-pin from that most-recent legacy snapshot so AceDB-stripped keys
    -- are never silently overwritten with the newer default.
    local curHashNow = Compatibility.GetCurrentDefaultsFingerprint()
    local downgradeDB = {
        global = {
            _shippedProfileDefaults = { __perf02Legacy = { alpha = 1 } }, -- written by older QUI
            _shippedProfileDefaultsBlob = reloadedDB.global._shippedProfileDefaultsBlob,
            _shippedProfileDefaultsHash = curHashNow,
        },
        sv = {
            profiles = {
                RoundTrippedFromOld = { _defaultsVersion = 3, _shippedDefaultsHash = curHashNow, __perf02Legacy = {} },
                CreatedOnOld = { _defaultsVersion = 3, __perf02Legacy = {} },
            },
        },
    }
    Compatibility.RunShippedDefaultsMaintenance(downgradeDB, { compact = true })
    check("stable->beta->stable->beta round-trip re-pins legacy default (1) after AceDB logout strip",
        rawget(downgradeDB.sv.profiles.RoundTrippedFromOld.__perf02Legacy, "alpha") == 1)
    check("re-upgrade after downgrade still pins profile created on older version",
        rawget(downgradeDB.sv.profiles.CreatedOnOld.__perf02Legacy, "alpha") == 1)

    -- 6c2. AceDB wildcard '*' and '**' defaults pin existing concrete sibling entries without writing
    -- literal wildcard keys, and '**' respects explicit child overrides!
    ns.defaults.profile.__perf02Wildcard = { ["*"] = { width = 250, color = { 1, 1, 1 } } }
    ns.defaults.profile.__perf02DoubleStar = {
        ["**"] = { width = 250, height = 20 },
        mainhand = { width = 90 },
    }
    ns.DEFAULTS_FINGERPRINT = Compatibility.ComputeDefaultsFingerprint(ns.defaults.profile)
    local wildcardDB = {
        global = {},
        sv = {
            profiles = {
                Stripped = { _defaultsVersion = 3 },
                Configured = {
                    _defaultsVersion = 3,
                    __perf02Wildcard = {
                        mainhand = { enabled = true },
                    },
                    __perf02DoubleStar = {
                        mainhand = {},
                        offhand = {},
                    },
                },
            },
        },
    }
    Compatibility.RunShippedDefaultsMaintenance(wildcardDB, { compact = true })
    ns.defaults.profile.__perf02Wildcard = { ["*"] = { width = 300, color = { 1, 1, 1 } } }
    ns.defaults.profile.__perf02DoubleStar = {
        ["**"] = { width = 300, height = 25 },
        mainhand = { width = 90 },
    }
    ns.DEFAULTS_FINGERPRINT = Compatibility.ComputeDefaultsFingerprint(ns.defaults.profile)
    Compatibility.RunShippedDefaultsMaintenance(wildcardDB, { compact = true })
    check("wildcard '*' default change writes NOTHING to stripped profile; '**' pins inherited leaf on explicit sibling without literal '**' junk",
        rawget(wildcardDB.sv.profiles.Stripped, "__perf02Wildcard") == nil
            and type(rawget(wildcardDB.sv.profiles.Stripped, "__perf02DoubleStar")) == "table"
            and rawget(wildcardDB.sv.profiles.Stripped.__perf02DoubleStar, "**") == nil
            and type(rawget(wildcardDB.sv.profiles.Stripped.__perf02DoubleStar, "mainhand")) == "table"
            and rawget(wildcardDB.sv.profiles.Stripped.__perf02DoubleStar.mainhand, "height") == 20
            and rawget(wildcardDB.sv.profiles.Stripped.__perf02DoubleStar.mainhand, "width") == nil)
    check("wildcard '*' default change pins existing concrete entry without writing literal '*' key",
        rawget(wildcardDB.sv.profiles.Configured.__perf02Wildcard, "*") == nil
            and rawget(wildcardDB.sv.profiles.Configured.__perf02Wildcard.mainhand, "width") == 250)
    check("wildcard '**' preserves explicit child override (mainhand.width stays nil/90) while pinning inherited leaf",
        rawget(wildcardDB.sv.profiles.Configured.__perf02DoubleStar, "**") == nil
            and rawget(wildcardDB.sv.profiles.Configured.__perf02DoubleStar.mainhand, "width") == nil
            and rawget(wildcardDB.sv.profiles.Configured.__perf02DoubleStar.mainhand, "height") == 20
            and rawget(wildcardDB.sv.profiles.Configured.__perf02DoubleStar.offhand, "width") == 250
            and rawget(wildcardDB.sv.profiles.Configured.__perf02DoubleStar.offhand, "height") == 20)

    -- 6c3. Nested wildcard overrides (outer '**' + inner '*'/'**' + missing nested branches)
    ns.defaults.profile.__perf02NestedWild = {
        ["**"] = {
            slots = {
                ["*"] = { width = 200, gap = 4 },
                ["**"] = { pad = 10 },
                inherited = { alpha = 1 },
            },
        },
        mainhand = {
            slots = {
                primary = { width = 90 },
                inherited = { overridden = true },
            },
        },
    }
    ns.DEFAULTS_FINGERPRINT = Compatibility.ComputeDefaultsFingerprint(ns.defaults.profile)
    local nestedWildDB = {
        global = {},
        sv = {
            profiles = {
                Present = {
                    _defaultsVersion = 3,
                    __perf02NestedWild = {
                        mainhand = { slots = { primary = {}, secondary = {} } },
                    },
                },
                MissingSlots = {
                    _defaultsVersion = 3,
                    __perf02NestedWild = {
                        mainhand = {},
                    },
                },
            },
        },
    }
    Compatibility.RunShippedDefaultsMaintenance(nestedWildDB, { compact = true })
    ns.defaults.profile.__perf02NestedWild = {
        ["**"] = {
            slots = {
                ["*"] = { width = 250, gap = 6 },
                ["**"] = { pad = 14 },
                inherited = { alpha = 2 },
            },
        },
        mainhand = {
            slots = {
                primary = { width = 90 },
                inherited = { overridden = true },
            },
        },
    }
    ns.DEFAULTS_FINGERPRINT = Compatibility.ComputeDefaultsFingerprint(ns.defaults.profile)
    Compatibility.RunShippedDefaultsMaintenance(nestedWildDB, { compact = true })
    local presMH = nestedWildDB.sv.profiles.Present.__perf02NestedWild.mainhand.slots
    local missMH = nestedWildDB.sv.profiles.MissingSlots.__perf02NestedWild.mainhand.slots
    check("nested '**' + '*'/'**' keeps explicit primary.width=nil/90 while pinning primary.pad & secondary.width",
        rawget(presMH.primary, "width") == nil
            and rawget(presMH.primary, "pad") == 10
            and rawget(presMH.secondary, "width") == 200
            and rawget(presMH.secondary, "pad") == 10
            and type(rawget(presMH, "inherited")) == "table"
            and rawget(presMH.inherited, "alpha") == 1
            and rawget(presMH.inherited, "overridden") == nil)
    check("missing nested branch under outer '**' pins inherited leaves while preserving explicit overrides",
        type(missMH) == "table"
            and type(rawget(missMH, "inherited")) == "table"
            and rawget(missMH.inherited, "alpha") == 1
            and rawget(missMH.inherited, "overridden") == nil
            and type(rawget(missMH, "primary")) == "table"
            and rawget(missMH.primary, "pad") == 10
            and rawget(missMH.primary, "width") == nil)
    ns.defaults.profile.__perf02NestedWild = nil
    ns.defaults.profile.__perf02Wildcard = nil
    ns.defaults.profile.__perf02DoubleStar = nil

    -- 6d. True->false default change & AceDB-stripped missing parent branch pinning
    ns.defaults.profile.__perf02BoolBranch = { flag = true, nested = { val = 10 } }
    ns.DEFAULTS_FINGERPRINT = Compatibility.ComputeDefaultsFingerprint(ns.defaults.profile)
    local boolDB = {
        global = {},
        sv = { profiles = { Default = { _defaultsVersion = 3 } } },
    }
    Compatibility.RunShippedDefaultsMaintenance(boolDB, { compact = true })
    ns.defaults.profile.__perf02BoolBranch = { flag = false, nested = { val = 20 } }
    ns.DEFAULTS_FINGERPRINT = Compatibility.ComputeDefaultsFingerprint(ns.defaults.profile)
    Compatibility.RunShippedDefaultsMaintenance(boolDB, { compact = true })
    local pinnedBranch = rawget(boolDB.sv.profiles.Default, "__perf02BoolBranch")
    check("true->false default change and stripped parent branch are pinned accurately",
        type(pinnedBranch) == "table"
            and rawget(pinnedBranch, "flag") == true
            and type(rawget(pinnedBranch, "nested")) == "table"
            and rawget(pinnedBranch.nested, "val") == 10)
    ns.defaults.profile.__perf02BoolBranch = nil

    -- 6e. Explicit table mode clears obsolete compact metadata
    Compatibility.RunShippedDefaultsMaintenance(boolDB, { compact = false })
    check("explicit table mode clears obsolete compact blob and hash",
        type(boolDB.global._shippedProfileDefaults) == "table"
            and boolDB.global._shippedProfileDefaultsBlob == nil
            and boolDB.global._shippedProfileDefaultsHash == nil)

    -- Restore ns.defaults.profile and ns.DEFAULTS_FINGERPRINT
    ns.defaults.profile.__perf02Legacy = nil
    ns.DEFAULTS_FINGERPRINT = savedFingerprint
end

----------------------------------------------------------------------------
-- 7. Table-mode in-memory fast path & external replacement invalidation
----------------------------------------------------------------------------
do
    local db = {
        global = {},
        sv = {
            profiles = {
                Default = { _defaultsVersion = 3, general = {} },
            },
        },
    }
    Compatibility.RunShippedDefaultsMaintenance(db)
    check("table mode writes _shippedProfileDefaults table without compact keys",
        type(db.global._shippedProfileDefaults) == "table"
            and db.global._shippedProfileDefaultsBlob == nil
            and db.global._shippedProfileDefaultsHash == nil)

    Compatibility.ResetStats()
    Compatibility.RunShippedDefaultsMaintenance(db)
    local s = Compatibility._stats
    check("table mode second call hits fast path with 0 PinDefaultsRecursive & 0 DeepEqual",
        s.fastPathHits == 1 and s.pinRecursiveCalls == 0 and s.deepEqualCalls == 0 and s.snapshotWrites == 0)

    -- External replacement of _shippedProfileDefaults (as unit tests do) bypasses fast path
    db.global._shippedProfileDefaults = { general = { uiScale = 0.123 } }
    Compatibility.ResetStats()
    Compatibility.RunShippedDefaultsMaintenance(db)
    check("manual _shippedProfileDefaults replacement bypasses fast path and pins old default",
        rawget(db.sv.profiles.Default.general, "uiScale") == 0.123
            and Compatibility._stats.fastPathHits == 0)
end

----------------------------------------------------------------------------
-- 8. Single pins:ApplyAllForDB in QUICore:OnInitialize & OnProfileChanged
----------------------------------------------------------------------------
do
    local savedQUI = _G.QUI
    local savedLibStub = _G.LibStub
    local savedC_Timer = _G.C_Timer
    local savedInCombat = _G.InCombatLockdown
    local savedUIParent = _G.UIParent
    local savedGetScreenWidth = _G.GetScreenWidth
    local savedGetScreenHeight = _G.GetScreenHeight
    local savedC_ChallengeMode = _G.C_ChallengeMode

    local pinCalls = {}
    local maintOptsSeen = nil
    local dualSpecShouldSwitch = false

    local fakeDB
    local callbacks = {}
    local function MakeFakeDB()
        callbacks = {}
        local currentProfile = "Default"
        local dbObj = {
            global = {},
            profile = { general = { uiScale = 0.7 } },
            sv = { profiles = { Default = { _defaultsVersion = 3, _schemaVersion = Migrations.CURRENT_SCHEMA_VERSION } } },
            RegisterCallback = function(target, eventName, methodName)
                callbacks[eventName] = { target = target, method = methodName }
            end,
            GetCurrentProfile = function() return currentProfile end,
            SetProfile = function(self, name)
                currentProfile = name
                self.sv.profiles[name] = self.sv.profiles[name]
                    or { _defaultsVersion = 3, _schemaVersion = Migrations.CURRENT_SCHEMA_VERSION }
                local cb = callbacks.OnProfileChanged
                if cb then
                    cb.target[cb.method](cb.target, "OnProfileChanged", self, name)
                end
            end,
        }
        return dbObj
    end

    local fakeDualSpec = {
        EnhanceDatabase = function(_, dbObj)
            if dualSpecShouldSwitch then
                dbObj:SetProfile("DualSpecAlt")
            end
        end,
    }

    _G.LibStub = function(name)
        if name == "LibDualSpec-1.0" then return fakeDualSpec end
        return nil
    end
    _G.C_Timer = { After = function() end }
    _G.InCombatLockdown = function() return false end
    _G.UIParent = { GetScale = function() return 0.7 end, SetScale = function() end }
    _G.GetScreenWidth = function() return 1920 end
    _G.GetScreenHeight = function() return 1080 end
    _G.C_ChallengeMode = nil

    local mainNS = {
        L = setmetatable({}, { __index = function(_, k) return k end }),
        defaults = ns.defaults,
        Helpers = { DeepCopy = ns.Helpers.DeepCopy, AssetPath = "" },
        SafeCall = function(_, fn, ...) return pcall(fn, ...) end,
        SafeCallMethod = function(_, obj, method, ...) return pcall(obj[method], obj, ...) end,
        Compatibility = {
            CreateDatabase = function()
                fakeDB = MakeFakeDB()
                return fakeDB
            end,
            RunShippedDefaultsMaintenance = function(_, opts)
                maintOptsSeen = opts
            end,
        },
        Settings = {
            Pins = {
                HandleProfileEvent = function() pinCalls[#pinCalls + 1] = "HandleProfileEvent" end,
                PrepareActiveProfileForApply = function() pinCalls[#pinCalls + 1] = "PrepareActiveProfileForApply" end,
                ApplyProfileFeaturePins = function() pinCalls[#pinCalls + 1] = "ApplyProfileFeaturePins" end,
                ApplyAllForDB = function() pinCalls[#pinCalls + 1] = "ApplyAllForDB" end,
            },
        },
    }
    -- Load real core/migrations.lua and real core/compatibility.lua (for real QUI:BackwardsCompat)
    assert(loadfile("core/migrations.lua"))("QUI", mainNS)

    local fakeQUI = {
        DebugPrint = function() end,
        AuraElements = {},
        NewModule = function(_, name)
            local mod = {
                RegisterEvent = function() end,
                UnregisterEvent = function() end,
            }
            return mod
        end,
    }
    _G.QUI = fakeQUI
    assert(loadfile("core/compatibility.lua"))("QUI", mainNS)
    mainNS.Compatibility.CreateDatabase = function()
        fakeDB = MakeFakeDB()
        return fakeDB
    end
    local realRunMaint = mainNS.Compatibility.RunShippedDefaultsMaintenance
    mainNS.Compatibility.RunShippedDefaultsMaintenance = function(dbObj, opts)
        maintOptsSeen = opts
        return realRunMaint(dbObj, opts)
    end

    assert(loadfile("core/main.lua"))("QUI", mainNS)
    local core = fakeQUI.QUICore

    local function countCalls(name)
        local n = 0
        for _, v in ipairs(pinCalls) do
            if v == name then n = n + 1 end
        end
        return n
    end

    -- Case A: OnInitialize without DualSpec profile switch
    pinCalls = {}
    maintOptsSeen = nil
    dualSpecShouldSwitch = false
    core:OnInitialize()
    fakeQUI.db = fakeDB
    fakeQUI:BackwardsCompat()
    check("OnInitialize requests compact shipped-defaults maintenance",
        type(maintOptsSeen) == "table" and maintOptsSeen.compact == true)
    check("OnInitialize + OnEnable BackwardsCompat runs ApplyAllForDB exactly once",
        countCalls("ApplyAllForDB") == 1, "calls=" .. table.concat(pinCalls, ","))
    check("OnInitialize pin order is Prepare -> FeaturePins -> ApplyAllForDB",
        pinCalls[1] == "PrepareActiveProfileForApply"
            and pinCalls[2] == "ApplyProfileFeaturePins"
            and pinCalls[3] == "ApplyAllForDB",
        "calls=" .. table.concat(pinCalls, ","))
    check("OnInitialize clears _deferPinApply and _appliedPinsInProfileChange",
        mainNS._deferPinApply == nil and core._appliedPinsInProfileChange == nil)

    -- Case B: OnInitialize WITH synchronous DualSpec switch + subsequent QUI:OnEnable BackwardsCompat
    pinCalls = {}
    dualSpecShouldSwitch = true
    core:OnInitialize()
    fakeQUI.db = fakeDB
    fakeQUI:BackwardsCompat()
    check("OnInitialize + synchronous DualSpec + OnEnable BackwardsCompat runs ApplyAllForDB once",
        countCalls("ApplyAllForDB") == 1, "calls=" .. table.concat(pinCalls, ","))
    check("OnInitialize with DualSpec switch cleans up _appliedPinsInProfileChange and startup latch",
        core._appliedPinsInProfileChange == nil and mainNS._startupTierPassDone == nil)

    -- Case B1: Deferred PLAYER_LOGIN DualSpec switch BEFORE QUI:OnEnable BackwardsCompat
    pinCalls = {}
    dualSpecShouldSwitch = false
    core:OnInitialize()
    fakeQUI.db = fakeDB
    -- Simulate LibDualSpec PLAYER_LOGIN firing BEFORE AceAddon QUI:OnEnable()
    fakeDB:SetProfile("DeferredDualSpecAlt")
    fakeQUI:BackwardsCompat()
    check("Deferred PLAYER_LOGIN DualSpec before OnEnable applies pins once for Default + once for Alt (not Alt twice)",
        countCalls("ApplyAllForDB") == 2 and mainNS._startupTierPassDone == nil,
        "calls=" .. table.concat(pinCalls, ","))

    -- Case B2: Failed migration in OnInitialize defers pin application until OnEnable retries so
    -- migration backup retains original unpinned values AND ApplyAllForDB runs only once!
    pinCalls = {}
    local origApplyAll = mainNS.Settings.Pins.ApplyAllForDB
    mainNS.Settings.Pins.ApplyAllForDB = function(selfPins, dbObj)
        pinCalls[#pinCalls + 1] = "ApplyAllForDB"
        -- Simulate pin mutation of uiScale to 0.93 when pins apply
        if dbObj and dbObj.sv and dbObj.sv.profiles and dbObj.sv.profiles.Default then
            dbObj.sv.profiles.Default.general = dbObj.sv.profiles.Default.general or {}
            dbObj.sv.profiles.Default.general.uiScale = 0.93
        end
    end
    local throwOnce = true
    local realRunOnProfile = mainNS.Migrations.RunOnProfile
    mainNS.Migrations.RunOnProfile = function(prof)
        if throwOnce then
            throwOnce = false
            error("injected transient migration failure")
        end
        return realRunOnProfile(prof)
    end
    core:OnInitialize()
    fakeDB.sv.profiles.Default._schemaVersion = 61
    fakeDB.sv.profiles.Default.general = { uiScale = 0.7 }
    check("failed OnInitialize migration skips pin apply and leaves _startupTierPassDone unset",
        mainNS._startupTierPassDone == nil and mainNS._deferPinApply == nil
            and countCalls("ApplyAllForDB") == 0
            and fakeDB.sv.profiles.Default.general.uiScale == 0.7)
    fakeQUI.db = fakeDB
    fakeQUI:BackwardsCompat()
    mainNS.Migrations.RunOnProfile = realRunOnProfile
    local backup = fakeDB.sv.profiles.Default._migrationBackup
    local backupSnap = backup and backup.slots and backup.slots[1] and backup.slots[1].snapshot
    local backupScale = backupSnap and backupSnap.general and backupSnap.general.uiScale
    check("OnEnable BackwardsCompat retries schema 61 with untouched backup (0.7) and applies pins once",
        fakeDB.sv.profiles.Default._schemaVersion == mainNS.Migrations.CURRENT_SCHEMA_VERSION
            and backupScale == 0.7
            and fakeDB.sv.profiles.Default.general.uiScale == 0.93
            and countCalls("ApplyAllForDB") == 1
            and countCalls("ApplyProfileFeaturePins") == 1,
        ("backupScale=%s calls=%s"):format(tostring(backupScale), table.concat(pinCalls, ",")))

    -- Case B2b: Failed OnInitialize migration + deferred PLAYER_LOGIN DualSpec before OnEnable
    -- retries once on switch and does NOT double-apply on OnEnable!
    pinCalls = {}
    throwOnce = true
    mainNS.Migrations.RunOnProfile = function(prof)
        if throwOnce then
            throwOnce = false
            error("injected transient migration failure 2")
        end
        return realRunOnProfile(prof)
    end
    core:OnInitialize()
    fakeQUI.db = fakeDB
    fakeDB:SetProfile("DeferredAfterFail")
    fakeQUI:BackwardsCompat()
    mainNS.Migrations.RunOnProfile = realRunOnProfile
    mainNS.Settings.Pins.ApplyAllForDB = origApplyAll
    check("failed OnInitialize + deferred DualSpec before OnEnable applies pins once (not twice)",
        countCalls("ApplyAllForDB") == 1 and mainNS._startupTierPassDone == nil,
        "calls=" .. table.concat(pinCalls, ","))

    -- Case B3: Migration exception inside BackwardsCompat must NOT leak _deferPinApply to later imports
    local origBC = fakeQUI.BackwardsCompat
    fakeQUI.BackwardsCompat = function() error("injected migration error") end
    pinCalls = {}
    core:OnProfileChanged("OnProfileChanged", fakeDB, "CrashSwitch")
    fakeQUI.BackwardsCompat = origBC
    check("BackwardsCompat exception clears _deferPinApply and _preserveStartupTierPass",
        mainNS._deferPinApply == nil and mainNS._preserveStartupTierPass == nil)
    pinCalls = {}
    mainNS.Migrations.Run(fakeDB)
    check("full import Migrations.Run after earlier error still applies pins",
        pinCalls[1] == "PrepareActiveProfileForApply"
            and pinCalls[2] == "ApplyProfileFeaturePins"
            and pinCalls[3] == "ApplyAllForDB",
        "calls=" .. table.concat(pinCalls, ","))

    -- Case C: OnProfileChanged after startup runs ApplyAllForDB once AND leaves startup latch nil
    -- so subsequent imports and switches still migrate and apply pins!
    pinCalls = {}
    mainNS._startupTierPassDone = nil
    mainNS._startupEnablePending = nil
    core:OnProfileChanged("OnProfileChanged", fakeDB, "ManualSwitch")
    check("OnProfileChanged runs ApplyAllForDB exactly once",
        countCalls("ApplyAllForDB") == 1, "calls=" .. table.concat(pinCalls, ","))
    check("OnProfileChanged pin order is HandleProfileEvent -> Prepare -> FeaturePins -> ApplyAllForDB",
        pinCalls[1] == "HandleProfileEvent"
            and pinCalls[2] == "PrepareActiveProfileForApply"
            and pinCalls[3] == "ApplyProfileFeaturePins"
            and pinCalls[4] == "ApplyAllForDB",
        "calls=" .. table.concat(pinCalls, ","))
    check("post-OnEnable OnProfileChanged leaves _startupTierPassDone nil",
        mainNS._startupTierPassDone == nil)

    -- Import-style BackwardsCompat right after a post-OnEnable switch MUST migrate & apply pins!
    fakeDB.sv.profiles.ImportedAfterSwitch = { _schemaVersion = 61, general = { uiScale = 0.76 } }
    pinCalls = {}
    fakeQUI:BackwardsCompat()
    check("import BackwardsCompat after post-OnEnable switch migrates schema 61->62 and applies pins",
        fakeDB.sv.profiles.ImportedAfterSwitch._schemaVersion == mainNS.Migrations.CURRENT_SCHEMA_VERSION
            and countCalls("ApplyAllForDB") == 1,
        "schema=" .. tostring(fakeDB.sv.profiles.ImportedAfterSwitch._schemaVersion)
            .. " calls=" .. table.concat(pinCalls, ","))

    -- Case C2: Second migration failure inside OnProfileChanged skips pin application (no double-apply/corrupt backup)
    pinCalls = {}
    local throwInSwitch = true
    mainNS.Migrations.RunOnProfile = function(prof)
        if throwInSwitch then
            throwInSwitch = false
            error("second migration failure in OnProfileChanged")
        end
        return realRunOnProfile(prof)
    end
    core:OnProfileChanged("OnProfileChanged", fakeDB, "FailInSwitch")
    mainNS.Migrations.RunOnProfile = realRunOnProfile
    check("failed BackwardsCompat in OnProfileChanged skips ApplyAllForDB",
        countCalls("ApplyAllForDB") == 0, "calls=" .. table.concat(pinCalls, ","))

    -- Case C3: Retry on below-floor profile (schema 46) runs ReseedStarterFlaggedProfiles BEFORE pins!
    pinCalls = {}
    local reseedOrder = {}
    local savedApplySeed = mainNS.ApplyNewProfileSeed
    mainNS.ApplyNewProfileSeed = function(rawProf)
        reseedOrder[#reseedOrder + 1] = "reseed"
        rawProf.general = rawProf.general or {}
        rawProf.general.uiScale = 0.67
    end
    local savedApplyAllOrder = mainNS.Settings.Pins.ApplyAllForDB
    mainNS.Settings.Pins.ApplyAllForDB = function(_, dbObj)
        pinCalls[#pinCalls + 1] = "ApplyAllForDB"
        reseedOrder[#reseedOrder + 1] = "pins"
        if dbObj and dbObj.sv and dbObj.sv.profiles and dbObj.sv.profiles.BelowFloor then
            dbObj.sv.profiles.BelowFloor.general = dbObj.sv.profiles.BelowFloor.general or {}
            dbObj.sv.profiles.BelowFloor.general.uiScale = 0.93
        end
    end
    fakeDB.sv.profiles.BelowFloor = { _schemaVersion = 46, _needsStarterReseed = true, general = { uiScale = 0.7 } }
    mainNS._deferredStartupPinsNeeded = true
    fakeQUI:BackwardsCompat()
    mainNS.ApplyNewProfileSeed = savedApplySeed
    mainNS.Settings.Pins.ApplyAllForDB = savedApplyAllOrder
    check("retry BackwardsCompat runs starter reseed BEFORE pins so pinned uiScale (0.93) wins",
        reseedOrder[1] == "reseed" and reseedOrder[2] == "pins"
            and fakeDB.sv.profiles.BelowFloor.general.uiScale == 0.93
            and mainNS._deferredStartupPinsNeeded == nil,
        "order=" .. table.concat(reseedOrder, ",") .. " scale=" .. tostring(fakeDB.sv.profiles.BelowFloor.general.uiScale))

    -- Case C4: pins_lifecycle suppresses SyncProfileFeatureSources while _deferredStartupPinsNeeded is set
    local lifecycleSyncCount = 0
    local lifecycleDBCallbacks = {}
    local lifecycleNS = {
        Settings = {
            Pins = {
                SyncProfileFeatureSources = function() lifecycleSyncCount = lifecycleSyncCount + 1 end,
            },
        },
        Addon = {
            RegisterPostInitialize = function(_, fn)
                fn({
                    db = {
                        RegisterCallback = function(target, ev, method)
                            lifecycleDBCallbacks[ev] = { target = target, method = method }
                        end,
                    },
                })
            end,
        },
    }
    assert(loadfile("core/settings/pins_lifecycle.lua"))("QUI", lifecycleNS)
    lifecycleNS._deferredStartupPinsNeeded = true
    lifecycleDBCallbacks.OnProfileShutdown.target:SyncProfileFeatures("OnProfileShutdown", fakeDB)
    check("pins_lifecycle suppresses SyncProfileFeatureSources while startup pins remain deferred",
        lifecycleSyncCount == 0)
    lifecycleNS._deferredStartupPinsNeeded = nil
    lifecycleDBCallbacks.OnProfileShutdown.target:SyncProfileFeatures("OnProfileShutdown", fakeDB)
    check("pins_lifecycle runs SyncProfileFeatureSources once startup pins are applied",
        lifecycleSyncCount == 1)

    -- Case C5: Failed OnInitialize migration does NOT touch self.db.profile (no AceDB default materialization)
    local profileMaterialized = false
    local savedCreateDB = mainNS.Compatibility.CreateDatabase
    mainNS.Compatibility.CreateDatabase = function()
        local rawProfiles = { Default = { _defaultsVersion = 3, _schemaVersion = 61, general = { uiScale = 0.7 } } }
        local lazyDB = setmetatable({
            global = {},
            keys = { profile = "Default" },
            sv = { profiles = rawProfiles },
            RegisterCallback = function() end,
            GetCurrentProfile = function() return "Default" end,
        }, {
            __index = function(_, k)
                if k == "profile" then
                    profileMaterialized = true
                    return rawProfiles.Default
                end
            end,
        })
        fakeDB = lazyDB
        return lazyDB
    end
    throwOnce = true
    mainNS.Migrations.RunOnProfile = function(prof)
        if throwOnce then
            throwOnce = false
            error("fail before backup")
        end
        return realRunOnProfile(prof)
    end
    core:OnInitialize()
    mainNS.Migrations.RunOnProfile = realRunOnProfile
    mainNS.Compatibility.CreateDatabase = savedCreateDB
    mainNS._deferredStartupPinsNeeded = nil
    mainNS._activeProfilePinsPending = nil
    mainNS._startupEnablePending = nil
    check("failed OnInitialize migration does not materialize AceDB db.profile defaults",
        profileMaterialized == false)

    -- Case D: Direct Migrations.Run (e.g. full profile import via BackwardsCompat) still applies pins
    pinCalls = {}
    mainNS.Migrations.Run(fakeDB)
    check("Direct Migrations.Run still runs PrepareActiveProfileForApply and ApplyAllForDB",
        pinCalls[1] == "PrepareActiveProfileForApply" and pinCalls[2] == "ApplyAllForDB",
        "calls=" .. table.concat(pinCalls, ","))

    _G.QUI = savedQUI
    _G.LibStub = savedLibStub
    _G.C_Timer = savedC_Timer
    _G.InCombatLockdown = savedInCombat
    _G.UIParent = savedUIParent
    _G.GetScreenWidth = savedGetScreenWidth
    _G.GetScreenHeight = savedGetScreenHeight
    _G.C_ChallengeMode = savedC_ChallengeMode
end

----------------------------------------------------------------------------
-- 9. MigLog short-circuit when QUI_MIGRATION_DEBUG is off
----------------------------------------------------------------------------
do
    local savedDebug = _G.QUI_MIGRATION_DEBUG
    local savedLog = _G.QUI_MIGRATION_LOG
    _G.QUI_MIGRATION_DEBUG = nil
    _G.QUI_MIGRATION_LOG = nil

    local anchorIndexed = false
    local fa = setmetatable({}, {
        __index = function()
            anchorIndexed = true
            return nil
        end,
    })
    local profile = {
        _schemaVersion = Migrations.CURRENT_SCHEMA_VERSION,
        frameAnchoring = fa,
    }

    local changed = Migrations.RunOnProfile(profile)
    check("up-to-date RunOnProfile returns false", changed == false)
    check("up-to-date RunOnProfile does not allocate QUI_MIGRATION_LOG when debug is off", _G.QUI_MIGRATION_LOG == nil)
    check("RunOnProfile does not index frameAnchoring.debuffFrame when debug is off", not anchorIndexed)

    -- Real migration step STILL buffers per-profile headers & entries into QUI_MIGRATION_LOG with debug off
    local oldProfile = { _schemaVersion = 61, general = { uiScale = 0.7 } }
    Migrations.RunOnProfile(oldProfile)
    local sawHeader = false
    if type(_G.QUI_MIGRATION_LOG) == "table" then
        for _, line in ipairs(_G.QUI_MIGRATION_LOG) do
            if type(line) == "string" and line:find("=== RunOnProfile:", 1, true) then
                sawHeader = true
                break
            end
        end
    end
    check("real migration records per-profile header in QUI_MIGRATION_LOG even with debug off",
        type(_G.QUI_MIGRATION_LOG) == "table" and #_G.QUI_MIGRATION_LOG >= 1 and sawHeader)

    _G.QUI_MIGRATION_LOG = nil
    _G.QUI_MIGRATION_DEBUG = true
    Migrations.RunOnProfile(profile)
    check("MigLog buffers per-login diagnostics when QUI_MIGRATION_DEBUG is enabled",
        type(_G.QUI_MIGRATION_LOG) == "table" and #_G.QUI_MIGRATION_LOG >= 2)

    _G.QUI_MIGRATION_DEBUG = savedDebug
    _G.QUI_MIGRATION_LOG = savedLog
end

----------------------------------------------------------------------------
-- 10. R5 Edge Cases: post-startup failed switch pin sync suppression,
--     sparse retry backups on materialized AceDB profile, schema-46
--     default re-materialization after starter reseed, and AceDB '**'
--     copyDefaults equivalence across stripped branches & parents
----------------------------------------------------------------------------
do
    -- 10a. AceDB copyDefaults property check for '**' on stripped explicit siblings/parents
    local function aceCopyDefaults(dest, src)
        for k, v in pairs(src) do
            if k == "*" or k == "**" then
                if type(v) == "table" then
                    for dk, dv in pairs(dest) do
                        if type(dv) == "table" and (k == "**" or src[dk] == nil) then
                            aceCopyDefaults(dv, v)
                        end
                    end
                end
            elseif type(v) == "table" then
                if not rawget(dest, k) then rawset(dest, k, {}) end
                if type(dest[k]) == "table" then
                    aceCopyDefaults(dest[k], v)
                    if src["**"] then
                        aceCopyDefaults(dest[k], src["**"])
                    end
                end
            elseif rawget(dest, k) == nil then
                rawset(dest, k, v)
            end
        end
        return dest
    end

    local function cloneTbl(t)
        if type(t) ~= "table" then return t end
        local o = {}
        for k, v in pairs(t) do o[k] = cloneTbl(v) end
        return o
    end

    local function deepEq(a, b)
        if type(a) ~= type(b) then return false end
        if type(a) ~= "table" then return a == b end
        for k, v in pairs(a) do if not deepEq(v, b[k]) then return false end end
        for k in pairs(b) do if a[k] == nil then return false end end
        return true
    end

    local savedMainDefaults = ns.defaults.profile
    local savedFP = ns.DEFAULTS_FINGERPRINT
    local oldDefs = {
        bars = {
            ["**"] = { width = 100, slots = { ["**"] = { height = 25 } } },
            mainhand = { height = 10, slots = { primary = { width = 90 } } },
        },
        simple = {
            ["**"] = { width = 100 },
            main = { height = 10 },
        },
    }
    local newDefs = {
        bars = {
            ["**"] = { width = 200, slots = { ["**"] = { height = 30 } } },
            mainhand = { height = 10, slots = { primary = { width = 90 } } },
            brandNew = { height = 12 }, -- brand-new sibling added in newDefs must adopt new '**' (200), not old (100)!
        },
        simple = {
            ["**"] = { width = 200 },
            main = { height = 10 },
        },
    }
    local shapes = {
        { name = "fully stripped", raw = { _defaultsVersion = 3 } },
        { name = "stripped mainhand", raw = { _defaultsVersion = 3, bars = {} } },
        { name = "stripped slots", raw = { _defaultsVersion = 3, bars = { mainhand = {} } } },
        { name = "stripped primary", raw = { _defaultsVersion = 3, bars = { mainhand = { slots = {} } } } },
        { name = "present primary", raw = { _defaultsVersion = 3, bars = { mainhand = { slots = { primary = {} } } } } },
    }
    for _, shape in ipairs(shapes) do
        local beforeView = aceCopyDefaults(cloneTbl(shape.raw), oldDefs)
        beforeView._defaultsVersion = nil
        beforeView._shippedDefaultsHash = nil

        ns.defaults.profile = oldDefs
        ns.DEFAULTS_FINGERPRINT = Compatibility.ComputeDefaultsFingerprint(oldDefs)
        local propDB = { global = {}, sv = { profiles = { P = cloneTbl(shape.raw) } } }
        Compatibility.RunShippedDefaultsMaintenance(propDB, { compact = true })

        ns.defaults.profile = newDefs
        ns.DEFAULTS_FINGERPRINT = Compatibility.ComputeDefaultsFingerprint(newDefs)
        Compatibility.RunShippedDefaultsMaintenance(propDB, { compact = true })

        local afterView = aceCopyDefaults(cloneTbl(propDB.sv.profiles.P), newDefs)
        local brandNewWidth = afterView.bars.brandNew.width
        afterView.bars.brandNew = nil
        afterView._defaultsVersion = nil
        afterView._shippedDefaultsHash = nil

        check("AceDB '**' copyDefaults equivalence preserved for shape: " .. shape.name,
            deepEq(beforeView, afterView) and brandNewWidth == 200,
            ("brandNewWidth=%s"):format(tostring(brandNewWidth)))
    end
    ns.defaults.profile = savedMainDefaults
    ns.DEFAULTS_FINGERPRINT = savedFP

    -- 10b. Post-startup failed OnProfileChanged suppresses SyncProfileFeatureSources until recovery
    local savedActivePending = ns._activeProfilePinsPending
    local savedDeferredStartup = ns._deferredStartupPinsNeeded
    ns._deferredStartupPinsNeeded = nil
    ns._activeProfilePinsPending = nil
    local syncCallsR6 = 0
    local origPinsR6 = ns.Settings and ns.Settings.Pins
    local r6Pins = {
        SyncProfileFeatureSources = function() syncCallsR6 = syncCallsR6 + 1 end,
        HandleProfileEvent = function() end,
        PrepareActiveProfileForApply = function() end,
        ApplyProfileFeaturePins = function() end,
        ApplyAllForDB = function() end,
    }
    ns.Settings = ns.Settings or {}
    ns.Settings.Pins = r6Pins
    local origPostInit = ns.Addon and ns.Addon.RegisterPostInitialize
    local lcCallback
    ns.Addon = ns.Addon or {}
    ns.Addon.RegisterPostInitialize = function(_, cb) lcCallback = cb end
    assert(loadfile("core/settings/pins_lifecycle.lua"))("QUI", ns)
    ns.Addon.RegisterPostInitialize = origPostInit
    local lcRegistered = {}
    local lcDB
    lcDB = {
        RegisterCallback = function(target, ev, method)
            lcRegistered[ev] = function() target[method](target, ev, lcDB) end
        end,
    }
    lcCallback({ db = lcDB })
    -- Post-startup switch fails migration -> sets _activeProfilePinsPending = true (with _deferredStartupPinsNeeded == nil)
    ns._activeProfilePinsPending = true
    lcRegistered.OnDatabaseShutdown()
    check("failed post-startup profile switch suppresses SyncProfileFeatureSources on shutdown", syncCallsR6 == 0)
    -- Recovery clears _activeProfilePinsPending -> shutdown sync resumes
    ns._activeProfilePinsPending = nil
    lcRegistered.OnDatabaseShutdown()
    check("SyncProfileFeatureSources resumes once post-startup pin preparation recovers", syncCallsR6 == 1)
    ns.Settings.Pins = origPinsR6
    ns._activeProfilePinsPending = savedActivePending
    ns._deferredStartupPinsNeeded = savedDeferredStartup

    -- 10c. Materialized AceDB profile retry backup stays sparse (strips db.defaults.profile)
    local AceDB = LibStub("AceDB-3.0")
    local AceSerializer = LibStub("AceSerializer-3.0")
    local origRunOnProfile = Migrations.RunOnProfile
    local retrySV = {
        profiles = {
            Default = {
                _schemaVersion = 61,
                general = { uiScale = 0.7 },
            },
        },
    }
    local retryDB = AceDB:New(retrySV, { profile = ns.defaults.profile }, "Default")
    -- Simulate shipped callback (e.g. conditional_overrides / HandleProfileEvent) materializing db.profile BEFORE retry!
    local _ = retryDB.profile
    check("AceDB materialized db.profile defaults onto active profile",
        rawget(retryDB, "profile") == retrySV.profiles.Default
            and retrySV.profiles.Default.general.font ~= nil)
    Migrations.Run(retryDB)
    local backupSnap = retrySV.profiles.Default._migrationBackup
        and retrySV.profiles.Default._migrationBackup.slots
        and retrySV.profiles.Default._migrationBackup.slots[1]
        and retrySV.profiles.Default._migrationBackup.slots[1].snapshot
    local serializedSnap = AceSerializer:Serialize(backupSnap)
    check("retry migration backup on materialized AceDB profile stays sparse and preserves user uiScale",
        type(backupSnap) == "table"
            and backupSnap.general and backupSnap.general.uiScale == 0.7
            and backupSnap.general.font == nil
            and type(serializedSnap) == "string" and #serializedSnap < 1000,
        ("backupBytes=%d"):format(type(serializedSnap) == "string" and #serializedSnap or -1))
    Migrations.RunOnProfile = origRunOnProfile

    -- 10d. Schema-46 recovery on an already-materialized AceDB profile re-materializes defaults
    local s46SV = {
        profileKeys = { ["Player - Realm"] = "Default" },
        profiles = {
            Default = {
                _schemaVersion = 46,
                general = { uiScale = 0.8 },
            },
        },
    }
    local s46DB = AceDB:New(s46SV, { profile = ns.defaults.profile }, "Default")
    local newProfileEvents = 0
    s46DB.RegisterCallback({}, "OnNewProfile", function() newProfileEvents = newProfileEvents + 1 end)
    -- Materialize before migration (like retry path)
    local matBefore = s46DB.profile
    local savedSeed = ns.ApplyNewProfileSeed
    ns.ApplyNewProfileSeed = function(rawP)
        rawP.general = { uiScale = 0.93 }
    end
    ns._deferPinApply = true
    Migrations.Run(s46DB)
    ns._deferPinApply = nil
    Compatibility.ReseedStarterFlaggedProfiles(s46DB)
    ns.ApplyNewProfileSeed = savedSeed
    check("schema-46 reseed on materialized profile preserves starter seed AND restores full AceDB defaults without firing OnNewProfile",
        s46DB.profile == matBefore
            and newProfileEvents == 0
            and s46DB.profile.general.uiScale == 0.93
            and s46DB.profile.general.keystoneRerollReminderDuration ~= nil
            and type(s46DB.profile.quiUnitFrames) == "table"
            and type(s46DB.profile.minimap) == "table")

    -- 10e. R7/R8: Real Pins:SyncProfileFeatureSources & HandleProfileFeatureSpecChanged with
    --      PRODUCTION schema (profileFeaturePins.sources + Helpers.GetCurrentSpecID + positive control),
    --      failed recovery preserving pending flags, and direct Migrations.Run schema-46 reseed order!
    do
        local liveSpec = 250
        local pinsNS = {
            Helpers = {
                DeepCopy = cloneTbl,
                GetCurrentSpecID = function() return liveSpec end,
            },
            Settings = {},
            SafeCall = function(_, fn, ...)
                return pcall(fn, ...)
            end,
            SafeCallMethod = function(_, obj, method, ...)
                return pcall(obj[method], obj, ...)
            end,
        }
        assert(loadfile("core/settings/pins.lua"))("QUI", pinsNS)
        local RealPins = pinsNS.Settings.Pins

        local pSV = {
            global = {
                profileFeaturePins = {
                    _version = 2,
                    sources = {
                        groupFrames = { profile = "Main", specID = 250 },
                    },
                    profiles = {},
                    optOuts = {},
                },
            },
            profileKeys = { ["Player - Realm"] = "Alt" },
            profiles = {
                Main = {
                    quiGroupFrames = {
                        party = { width = 286 },
                    },
                },
                Alt = {
                    quiGroupFrames = {
                        party = { width = 141 },
                    },
                },
            },
        }
        local pDB = AceDB:New(pSV, { profile = { quiGroupFrames = { party = { width = 200 } } } }, "Alt")
        RealPins._profileFeatureSpecID = 250

        -- Simulate failed post-startup DualSpec switch to Alt: pins are pending on Alt!
        pinsNS._activeProfilePinsPending = true
        local syncRes = RealPins:SyncProfileFeatureSources(pDB)
        check("Real Pins:SyncProfileFeatureSources returns false and preserves Main (286) while _activeProfilePinsPending",
            syncRes == false and pSV.profiles.Main.quiGroupFrames.party.width == 286)

        -- Spec change while _activeProfilePinsPending must NOT overwrite Main (286) with Alt's unpinned 141!
        liveSpec = 251
        local specRes = RealPins:HandleProfileFeatureSpecChanged(pDB)
        check("Real Pins:HandleProfileFeatureSpecChanged returns false and preserves Main (286) while _activeProfilePinsPending",
            specRes == false and pSV.profiles.Main.quiGroupFrames.party.width == 286)

        -- Unguarded positive control: once _activeProfilePinsPending is cleared, spec change DOES sync!
        pinsNS._activeProfilePinsPending = nil
        local unguardedRes = RealPins:HandleProfileFeatureSpecChanged(pDB)
        check("Positive control: unguarded spec change syncs Alt (141) back into Main when pins are NOT pending",
            unguardedRes == true and pSV.profiles.Main.quiGroupFrames.party.width == 141)

        -- Restore Main=286, verify failed direct Migrations.Run recovery keeps _activeProfilePinsPending = true!
        pSV.profiles.Main.quiGroupFrames.party.width = 286
        local origMigPins = ns.Settings and ns.Settings.Pins
        ns.Settings = ns.Settings or {}
        ns.Settings.Pins = {
            PrepareActiveProfileForApply = function() error("injected pin prep failure") end,
            ApplyProfileFeaturePins = function() end,
            ApplyAllForDB = function() end,
        }
        ns._activeProfilePinsPending = true
        local failOk = pcall(Migrations.Run, pDB)
        check("Failed pin recovery inside Migrations.Run leaves _activeProfilePinsPending armed",
            failOk == false and ns._activeProfilePinsPending == true)

        -- Direct Migrations.Run on schema-46 below-floor profile reseeds BEFORE applying pins!
        local directOrder = {}
        local savedSeedDirect = ns.ApplyNewProfileSeed
        ns.ApplyNewProfileSeed = function(rawP)
            directOrder[#directOrder + 1] = "reseed"
            rawP.quiGroupFrames = { party = { width = 150 } }
        end
        ns.Settings.Pins = {
            PrepareActiveProfileForApply = function() directOrder[#directOrder + 1] = "prepare" end,
            ApplyProfileFeaturePins = function()
                directOrder[#directOrder + 1] = "featurePins"
                pSV.profiles.Alt.quiGroupFrames.party.width = 286
            end,
            ApplyAllForDB = function() directOrder[#directOrder + 1] = "applyAll" end,
        }
        pSV.profiles.Alt._schemaVersion = 46
        pSV.profiles.Alt.quiGroupFrames = { party = { width = 141 } }
        ns._activeProfilePinsPending = true
        Migrations.Run(pDB)
        ns.ApplyNewProfileSeed = savedSeedDirect
        check("Direct Migrations.Run on schema-46 reseeds BEFORE applying pins and clears _activeProfilePinsPending",
            directOrder[1] == "reseed" and directOrder[2] == "prepare"
                and directOrder[3] == "featurePins" and directOrder[4] == "applyAll"
                and pSV.profiles.Alt.quiGroupFrames.party.width == 286
                and ns._activeProfilePinsPending == nil,
            "order=" .. table.concat(directOrder, ","))

        -- Standalone QUI:BackwardsCompat() also applies profile feature pins and clears _activeProfilePinsPending!
        local recoveredFeaturePins = 0
        ns.Settings.Pins = {
            PrepareActiveProfileForApply = function() end,
            ApplyProfileFeaturePins = function() recoveredFeaturePins = recoveredFeaturePins + 1 end,
            ApplyAllForDB = function() end,
        }
        local fakeQ = { db = pDB, DebugPrint = function() end }
        ns._activeProfilePinsPending = true
        _G.QUI.BackwardsCompat(fakeQ)
        check("Standalone QUI:BackwardsCompat applies profile feature pins and clears _activeProfilePinsPending",
            recoveredFeaturePins == 1 and ns._activeProfilePinsPending == nil)
        ns.Settings.Pins = origMigPins
    end

    -- 10f. R7/R8: Materialized AceDB schema-61 retry matches clean unmaterialized shape,
    --      mid-migration retry preserves original rollback snapshot, and ResetProfile (stored==0)
    --      retains base materialized seeding!
    do
        local cleanSV = {
            profileKeys = { ["Player - Realm"] = "Default" },
            profiles = {
                Default = {
                    _schemaVersion = 61,
                    general = { uiScale = 0.7 },
                },
            },
        }
        local cleanDB = AceDB:New(cleanSV, { profile = ns.defaults.profile }, "Default")
        Migrations.Run(cleanDB)
        local _ = cleanDB.profile
        cleanDB:RegisterDefaults(nil)

        local matSV = {
            profileKeys = { ["Player - Realm"] = "Default" },
            profiles = {
                Default = {
                    _schemaVersion = 61,
                    general = { uiScale = 0.7 },
                },
            },
        }
        local matDB = AceDB:New(matSV, { profile = ns.defaults.profile }, "Default")
        local matRef = matDB.profile
        Migrations.Run(matDB)
        local stillMat = (rawget(matDB, "profile") == matRef and matDB.profile.general.font ~= nil)
        matDB:RegisterDefaults(nil)

        local cleanCmp = cloneTbl(cleanSV.profiles.Default)
        local matCmp = cloneTbl(matSV.profiles.Default)
        cleanCmp._migrationBackup = nil
        matCmp._migrationBackup = nil
        check("materialized AceDB schema-61 retry matches clean unmaterialized migration shape identically",
            stillMat and deepEq(cleanCmp, matCmp) and rawget(matCmp, "quiUnitFrames") == nil,
            ("stillMat=%s matUF=%s"):format(tostring(stillMat), tostring(rawget(matCmp, "quiUnitFrames"))))

        -- Mid-migration retry preserves original pre-migration rollback snapshot (buffIconSize=99, no buffAuras)!
        local midSV = {
            profileKeys = { ["Player - Realm"] = "Default" },
            profiles = {
                Default = {
                    _schemaVersion = 61,
                    buffBorders = { enableBuffs = true, buffIconSize = 99 },
                },
            },
        }
        local midDB = AceDB:New(midSV, { profile = ns.defaults.profile }, "Default")
        local origFold = Migrations.FoldDefensiveIndicatorIntoElements
        local failMidOnce = true
        Migrations.FoldDefensiveIndicatorIntoElements = function(p)
            if failMidOnce then
                failMidOnce = false
                error("injected mid-migration crash after SeedAuraElements")
            end
            return origFold(p)
        end
        local midOk = pcall(Migrations.Run, midDB)
        Migrations.FoldDefensiveIndicatorIntoElements = origFold
        local _ = midDB.profile -- materialize before retry
        Migrations.Run(midDB)
        local midSnap = midSV.profiles.Default._migrationBackup
            and midSV.profiles.Default._migrationBackup.slots
            and midSV.profiles.Default._migrationBackup.slots[1]
            and midSV.profiles.Default._migrationBackup.slots[1].snapshot
        check("mid-migration retry preserves original pre-migration rollback snapshot (buffIconSize=99, no buffAuras)",
            midOk == false
                and type(midSnap) == "table"
                and midSnap.buffBorders and midSnap.buffBorders.buffIconSize == 99
                and midSnap.buffBorders.buffAuras == nil)

        -- ResetProfile (stored == 0) preserves base's materialized migration behavior
        local resetSV = {
            profileKeys = { ["Player - Realm"] = "Default" },
            profiles = { Default = {} },
        }
        local resetDB = AceDB:New(resetSV, { profile = ns.defaults.profile }, "Default")
        local _ = resetDB.profile -- materialized ResetProfile with stored == 0
        Migrations.Run(resetDB)
        resetDB:RegisterDefaults(nil)
        check("ResetProfile (stored==0) keeps base materialized schema stamp and migration seed",
            resetSV.profiles.Default._schemaVersion == Migrations.CURRENT_SCHEMA_VERSION
                and type(resetSV.profiles.Default.buffBorders) == "table"
                and type(resetSV.profiles.Default.buffBorders.buffAuras) == "table")
    end

    -- 10g. R8: Explicit false preservation + wildcard transitions + 300-case real AceDB-3.0 fuzz!
    do
        local savedMainDefaultsR7 = ns.defaults.profile
        local savedFPR7 = ns.DEFAULTS_FINGERPRINT

        -- Explicit false user setting preserved when shipped default flips true -> false or false -> true!
        do
            ns.defaults.profile = { general = { autoDeleteConfirm = true, otherFlag = false } }
            ns.DEFAULTS_FINGERPRINT = Compatibility.ComputeDefaultsFingerprint(ns.defaults.profile)
            local boolDB = {
                global = {},
                sv = { profiles = { P = { _defaultsVersion = 3, general = { autoDeleteConfirm = false, otherFlag = true } } } },
            }
            Compatibility.RunShippedDefaultsMaintenance(boolDB, { compact = true })
            ns.defaults.profile = { general = { autoDeleteConfirm = false, otherFlag = true } }
            ns.DEFAULTS_FINGERPRINT = Compatibility.ComputeDefaultsFingerprint(ns.defaults.profile)
            Compatibility.RunShippedDefaultsMaintenance(boolDB, { compact = true })
            check("explicit false user setting is preserved when shipped default flips true->false",
                boolDB.sv.profiles.P.general.autoDeleteConfirm == false
                    and boolDB.sv.profiles.P.general.otherFlag == true)
        end

        local transitionCases = {
            {
                name = "** removed -> explicit sibling (stripped)",
                oldDefs = { bars = { ["**"] = { width = 100, sub = { h = 10 } }, main = { label = "M" } } },
                newDefs = { bars = { main = { label = "M", width = 200, sub = { h = 20 } } } },
                raw = { _defaultsVersion = 3 },
                probePaths = { { "bars", "main", "width" }, { "bars", "main", "sub", "h" } },
            },
            {
                name = "explicit sibling -> ** (stripped, including nested subtable)",
                oldDefs = { bars = { main = { width = 100, sub = { h = 10 } } } },
                newDefs = { bars = { ["**"] = { width = 200, sub = { h = 20 } }, main = {} } },
                raw = { _defaultsVersion = 3 },
                probePaths = { { "bars", "main", "width" }, { "bars", "main", "sub", "h" } },
            },
            {
                name = "stripped explicit key -> table ** wildcard (Opus R7 repro)",
                oldDefs = { bars = { foo = { width = 100 } } },
                newDefs = { bars = { ["**"] = { width = 200 } } },
                raw = { _defaultsVersion = 3 },
                probePaths = { { "bars", "foo", "width" } },
            },
            {
                name = "stripped explicit key -> table * wildcard (Opus R7 repro)",
                oldDefs = { bars = { foo = { width = 100 } } },
                newDefs = { bars = { ["*"] = { width = 200 } } },
                raw = { _defaultsVersion = 3 },
                probePaths = { { "bars", "foo", "width" } },
            },
            {
                name = "creating branch activates earlier layer * wildcard (Astra R7 repro)",
                oldDefs = { bars = { main = { primary = { width = 100, height = 10 } } } },
                newDefs = { bars = { main = { ["*"] = { height = 20 } }, ["**"] = { primary = { width = 200, height = 10 } } } },
                raw = { _defaultsVersion = 3 },
                probePaths = { { "bars", "main", "primary", "width" }, { "bars", "main", "primary", "height" } },
            },
            {
                name = "creating branch activates earlier layer ** wildcard (Astra R7 variant)",
                oldDefs = { bars = { main = { primary = { width = 100, height = 10 } } } },
                newDefs = { bars = { main = { ["**"] = { height = 20 } }, ["**"] = { primary = { width = 200, height = 10 } } } },
                raw = { _defaultsVersion = 3 },
                probePaths = { { "bars", "main", "primary", "width" }, { "bars", "main", "primary", "height" } },
            },
            {
                name = "* -> explicit sibling on concrete raw entry",
                oldDefs = { bars = { ["*"] = { width = 100, sub = { h = 10 } } } },
                newDefs = { bars = { ["*"] = { width = 100, sub = { h = 10 } }, foo = { width = 200, sub = { h = 20 } } } },
                raw = { _defaultsVersion = 3, bars = { foo = { custom = true } } },
                probePaths = { { "bars", "foo", "width" }, { "bars", "foo", "sub", "h" } },
            },
            {
                name = "nested wildcard re-eval does not reinterpret old defaults as concrete (Astra R8 repro #1)",
                oldDefs = {
                    bars = {
                        main = {
                            primary = { ["*"] = { height = 20 } },
                            ["**"] = { slot = { width = 100, height = 10 } },
                        },
                    },
                },
                newDefs = {
                    bars = {
                        main = { ["*"] = {} },
                        ["**"] = { primary = { slot = { width = 200, height = 10 } } },
                    },
                },
                raw = { _defaultsVersion = 3 },
                probePaths = {
                    { "bars", "main", "primary", "slot", "width" },
                    { "bars", "main", "primary", "slot", "height" },
                },
            },
            {
                name = "layered explicit false overridden by later ** table default (Astra R8 repro #2)",
                oldDefs = {
                    bars = {
                        main = { slot = false },
                        ["**"] = { slot = { width = 100 } },
                    },
                },
                newDefs = {
                    bars = {
                        main = { slot = false },
                        ["**"] = { slot = { width = 200 } },
                    },
                },
                raw = { _defaultsVersion = 3 },
                probePaths = { { "bars", "main", "slot", "width" } },
            },
            {
                name = "mixed * and ** wildcards in the same layer preserve stripped default (Astra R9 repro #2)",
                oldDefs = {
                    bars = {
                        main = { height = 10 },
                    },
                },
                newDefs = {
                    bars = {
                        ["*"] = { height = 20 },
                        ["**"] = { width = 50 },
                    },
                },
                raw = { _defaultsVersion = 3 },
                probePaths = { { "bars", "main", "height" } },
                allowRemoved = true,
            },
            {
                name = "mixed * and ** wildcards in the same layer preserve both leaves across either pairs() order",
                oldDefs = {
                    bars = {
                        main = { height = 10, width = 10 },
                    },
                },
                newDefs = {
                    bars = {
                        ["*"] = { height = 20, width = 20 },
                        ["**"] = { width = 50 },
                    },
                },
                raw = { _defaultsVersion = 3 },
                probePaths = { { "bars", "main", "height" }, { "bars", "main", "width" } },
            },
            {
                name = "saved raw false under later ** table default preserves old implicit value (Opus R9 note #1)",
                oldDefs = {
                    bars = {
                        main = { slot = 5 },
                        ["**"] = { slot = { width = 100 } },
                    },
                },
                newDefs = {
                    bars = {
                        main = { slot = 5 },
                        ["**"] = { slot = { width = 200 } },
                    },
                },
                raw = { _defaultsVersion = 3, bars = { main = { slot = false } } },
                probePaths = { { "bars", "main", "slot", "width" } },
            },
            {
                name = "mixed * and ** snapshot serialization preserves wildcard precedence (Astra R10 repro)",
                oldDefs = { root = { a = 1, ["*"] = { ["**"] = { s2 = 4 } }, ["**"] = { t2 = {} }, b = 2 } },
                newDefs = { root = { ["**"] = { ["*"] = { s2 = 3 } } } },
                raw = { _defaultsVersion = 3, root = { extra = { custom = 99 } } },
                probePaths = { { "root", "extra", "t2", "s2" } },
                allowRemoved = true,
                allowNewKey = true,
            },
            {
                name = "mixed * and ** snapshot serialization with overlapping leaves preserves precedence across compact encode/decode",
                oldDefs = {
                    root = {
                        a = 1,
                        ["*"] = { s1 = 11, s2 = 22 },
                        ["**"] = { s1 = 33, s2 = 44 },
                        b = 2,
                    },
                },
                newDefs = {
                    root = {
                        ["*"] = { s1 = 99, s2 = 88 },
                    },
                },
                raw = { _defaultsVersion = 3, root = { extra = { custom = true } } },
                probePaths = { { "root", "extra", "s1" }, { "root", "extra", "s2" } },
            },
            {
                name = "mixed * table and false ** wildcard fallback preserves old branch (Astra R11 repro)",
                oldDefs = { root = { main = { width = 100, height = 20 } } },
                newDefs = {
                    root = {
                        ["*"] = { height = 20 },
                        ["**"] = false,
                        a = 1, b = 2, c = 3,
                    },
                },
                raw = { _defaultsVersion = 3 },
                probePaths = { { "root", "main", "height" } },
                verifyReload = true,
                extraCheck = function(tc, afterDB, reloadDB)
                    local firstW
                    for k in pairs(tc.newDefs.root) do
                        if k == "*" or k == "**" then firstW = k; break end
                    end
                    if firstW == "*" then
                        return type(afterDB.profile.root.main) == "table"
                            and afterDB.profile.root.main.width == 100
                            and type(reloadDB.profile.root.main) == "table"
                            and reloadDB.profile.root.main.width == 100
                    end
                    return true
                end,
            },
            {
                name = "mixed scalar * and false ** wildcard fallback preserves old scalar (Opus R11 repro)",
                oldDefs = { root = { foo = 5 } },
                newDefs = {
                    root = {
                        ["*"] = 5,
                        ["**"] = false,
                        k1 = 1, k2 = 2, k3 = 3, k4 = 4, k5 = 5, k6 = 6, k7 = 7, k8 = 8, k9 = 9,
                    },
                },
                raw = { _defaultsVersion = 3 },
                probePaths = { { "root", "foo" } },
            },
            {
                name = "mixed scalar * (non-colliding) and false ** persists across logout + second login fast path",
                oldDefs = { root = { foo = 5 } },
                newDefs = {
                    root = {
                        ["*"] = 6,
                        ["**"] = false,
                        k1 = 1, k2 = 2, k3 = 3, k4 = 4, k5 = 5, k6 = 6, k7 = 7, k8 = 8, k9 = 9,
                    },
                },
                raw = { _defaultsVersion = 3 },
                probePaths = { { "root", "foo" } },
                verifyReload = true,
            },
            {
                name = "explicit sibling -> * on concrete raw entry",
                oldDefs = { bars = { ["*"] = { width = 100, sub = { h = 10 } }, foo = { width = 200, sub = { h = 20 } } } },
                newDefs = { bars = { ["*"] = { width = 100, sub = { h = 10 } } } },
                raw = { _defaultsVersion = 3, bars = { foo = { custom = true } } },
                probePaths = { { "bars", "foo", "width" }, { "bars", "foo", "sub", "h" } },
            },
        }
        local function readPath(tbl, path)
            local cur = tbl
            for i = 1, #path do
                if type(cur) ~= "table" then return nil end
                cur = cur[path[i]]
            end
            return cur
        end
        for _, tc in ipairs(transitionCases) do
            local beforeSV = { profileKeys = { ["P - R"] = "P" }, profiles = { P = cloneTbl(tc.raw) } }
            local beforeDB = AceDB:New(beforeSV, { profile = tc.oldDefs }, "P")
            local expectedVals = {}
            for i, p in ipairs(tc.probePaths) do
                expectedVals[i] = readPath(beforeDB.profile, p)
            end

            ns.defaults.profile = tc.oldDefs
            ns.DEFAULTS_FINGERPRINT = Compatibility.ComputeDefaultsFingerprint(tc.oldDefs)
            local tDB = { global = {}, sv = { profiles = { P = cloneTbl(tc.raw) } } }
            Compatibility.RunShippedDefaultsMaintenance(tDB, { compact = true })

            ns.defaults.profile = tc.newDefs
            ns.DEFAULTS_FINGERPRINT = Compatibility.ComputeDefaultsFingerprint(tc.newDefs)
            Compatibility.RunShippedDefaultsMaintenance(tDB, { compact = true })

            local afterSV = { profileKeys = { ["P - R"] = "P" }, profiles = { P = cloneTbl(tDB.sv.profiles.P) } }
            local afterDB = AceDB:New(afterSV, { profile = tc.newDefs }, "P")
            local okAll = true
            for i, p in ipairs(tc.probePaths) do
                local afterVal = readPath(afterDB.profile, p)
                if not (tc.allowRemoved and afterVal == nil)
                    and not (tc.allowNewKey and expectedVals[i] == nil)
                    and not deepEq(expectedVals[i], afterVal) then
                    okAll = false
                    break
                end
            end
            local reloadDB = nil
            if okAll and tc.verifyReload then
                -- Simulate real PLAYER_LOGOUT AceDB strip + second login hitting fast path
                afterDB:RegisterDefaults(nil)
                tDB.sv.profiles.P = cloneTbl(afterSV.profiles.P)
                Compatibility.RunShippedDefaultsMaintenance(tDB, { compact = true })
                local reloadSV = { profileKeys = { ["P - R"] = "P" }, profiles = { P = cloneTbl(tDB.sv.profiles.P) } }
                reloadDB = AceDB:New(reloadSV, { profile = tc.newDefs }, "P")
                for i, p in ipairs(tc.probePaths) do
                    local reloadVal = readPath(reloadDB.profile, p)
                    if not (tc.allowRemoved and reloadVal == nil)
                        and not (tc.allowNewKey and expectedVals[i] == nil)
                        and not deepEq(expectedVals[i], reloadVal) then
                        okAll = false
                        break
                    end
                end
            end
            if okAll and tc.extraCheck then
                okAll = tc.extraCheck(tc, afterDB, reloadDB) == true
            end
            check("Real AceDB wildcard transition preserved: " .. tc.name, okAll)
        end

        -- 1,500-case deterministic fuzz against the REAL bundled AceDB-3.0 using a 31-bit safe
        -- Park-Miller LCG (exact in IEEE-754 double, real explicit false values + abundant * and **)!
        -- Uses stable node types (table keys vs scalar keys) so AceDB copyDefaults line 119
        -- incompatible scalar-false -> table schema changes are separated from supported upgrades.
        local pmSeed = 1234567
        local function rng(n)
            pmSeed = (pmSeed * 48271) % 2147483647
            return (pmSeed % n) + 1
        end
        local doubleStarCount, starCount, falseDefaultCount, falseRawCount = 0, 0, 0, 0
        local function genScalarDefault()
            local vr = rng(4)
            if vr == 1 then
                falseDefaultCount = falseDefaultCount + 1
                return false
            elseif vr == 2 then
                return true
            end
            return vr
        end
        local function genScalarRaw()
            if rng(2) == 1 then
                falseRawCount = falseRawCount + 1
                return false
            end
            return 99
        end
        -- Stable-type schema: keys "t1","t2" are always subtables, keys "s1","s2" are always scalars!
        local function genStableSchema(depth, allowedKeys)
            local t = {}
            local sKeys = (allowedKeys and allowedKeys.s) or { "s1", "s2" }
            local tKeys = (allowedKeys and allowedKeys.t) or { "t1", "t2" }
            for _, k in ipairs(sKeys) do
                if rng(3) == 1 then
                    t[k] = genScalarDefault()
                end
            end
            if depth < 2 then
                for _, k in ipairs(tKeys) do
                    local roll = rng(3)
                    if roll == 1 then
                        t[k] = genStableSchema(depth + 1)
                    elseif roll == 2 and depth == 1 and rng(4) == 1 then
                        -- Exercise Astra R8 #2: explicit false shadowed by later ** table default
                        falseDefaultCount = falseDefaultCount + 1
                        t[k] = false
                    end
                end
                local wRoll = rng(4)
                if wRoll == 1 then
                    starCount = starCount + 1
                    t["*"] = genStableSchema(depth + 1)
                elseif wRoll == 2 then
                    doubleStarCount = doubleStarCount + 1
                    t["**"] = genStableSchema(depth + 1)
                elseif wRoll == 3 then
                    -- Mixed '*' and '**' in the same layer (even with overlapping keys!) now
                    -- preserves exact wildcard precedence across compact blob encode/decode.
                    starCount = starCount + 1
                    doubleStarCount = doubleStarCount + 1
                    t["*"] = genStableSchema(depth + 1)
                    t["**"] = genStableSchema(depth + 1)
                end
            end
            return t
        end
        local function genStableRaw(depth)
            local t = {}
            for _, k in ipairs({ "s1", "s2" }) do
                if rng(4) == 1 then
                    t[k] = genScalarRaw()
                end
            end
            if depth < 2 then
                for _, k in ipairs({ "t1", "t2", "extra" }) do
                    if rng(4) == 1 then
                        t[k] = genStableRaw(depth + 1)
                    end
                end
            end
            return t
        end
        local function collectLeafPaths(tbl, prefix, out)
            for k, v in pairs(tbl) do
                if k ~= "_defaultsVersion" and k ~= "_shippedDefaultsHash" then
                    local p = {}
                    for i = 1, #prefix do p[i] = prefix[i] end
                    p[#p + 1] = k
                    if type(v) == "table" then
                        collectLeafPaths(v, p, out)
                    else
                        out[#out + 1] = { path = p, val = v }
                    end
                end
            end
        end
        local fuzzFailures = 0
        local unmaintainedFailures = 0
        for _ = 1, 3000 do
            local d1 = { root = genStableSchema(0) }
            local d2 = { root = genStableSchema(0) }
            local raw = { _defaultsVersion = 3, root = rng(2) == 1 and genStableRaw(0) or nil }

            -- Real AceDB login + RegisterDefaults(nil) logout strip on old defaults before upgrade
            local bSV = { profileKeys = { ["P - R"] = "P" }, profiles = { P = cloneTbl(raw) } }
            local bDB = AceDB:New(bSV, { profile = d1 }, "P")
            local _ = bDB.profile
            bDB:RegisterDefaults(nil) -- real AceDB removeDefaults logout strip

            -- Expected values come from a fresh login with the stripped profile under old defaults
            local expSV = { profileKeys = { ["P - R"] = "P" }, profiles = { P = cloneTbl(bSV.profiles.P) } }
            local expDB = AceDB:New(expSV, { profile = d1 }, "P")
            local oldLeaves = {}
            collectLeafPaths(expDB.profile, {}, oldLeaves)

            -- Positive control: verify unmaintained upgrade actually diverges on stripped profiles
            local noMaintSV = { profileKeys = { ["P - R"] = "P" }, profiles = { P = cloneTbl(bSV.profiles.P) } }
            local noMaintDB = AceDB:New(noMaintSV, { profile = d2 }, "P")
            for _, item in ipairs(oldLeaves) do
                local nmVal = readPath(noMaintDB.profile, item.path)
                if nmVal ~= nil and not deepEq(item.val, nmVal)
                    and not (item.val == false and type(nmVal) == "table") then
                    unmaintainedFailures = unmaintainedFailures + 1
                    break
                end
            end

            ns.defaults.profile = d1
            ns.DEFAULTS_FINGERPRINT = Compatibility.ComputeDefaultsFingerprint(d1)
            local fDB = { global = {}, sv = { profiles = { P = cloneTbl(bSV.profiles.P) } } }
            Compatibility.RunShippedDefaultsMaintenance(fDB, { compact = true })

            ns.defaults.profile = d2
            ns.DEFAULTS_FINGERPRINT = Compatibility.ComputeDefaultsFingerprint(d2)
            Compatibility.RunShippedDefaultsMaintenance(fDB, { compact = true })

            local aSV = { profileKeys = { ["P - R"] = "P" }, profiles = { P = cloneTbl(fDB.sv.profiles.P) } }
            local aDB = AceDB:New(aSV, { profile = d2 }, "P")
            for _, item in ipairs(oldLeaves) do
                local afterVal = readPath(aDB.profile, item.path)
                if afterVal ~= nil and not deepEq(item.val, afterVal) then
                    -- Ignore only AceDB-inherent incompatible schema flips (scalar false -> table)
                    if not (item.val == false and type(afterVal) == "table") then
                        fuzzFailures = fuzzFailures + 1
                        break
                    end
                end
            end
        end
        check("3000 randomized real-AceDB transitions (real RegisterDefaults(nil) strip, overlapping */**, false) have 0 mismatches",
            fuzzFailures == 0 and unmaintainedFailures >= 400 and doubleStarCount >= 1000 and starCount >= 1000
                and falseDefaultCount >= 1000 and falseRawCount >= 400,
            ("fuzzFailures=%d unmaintained=%d stars=%d doubleStars=%d falseDefs=%d falseRaws=%d"):format(
                fuzzFailures, unmaintainedFailures, starCount, doubleStarCount, falseDefaultCount, falseRawCount))

        -- Astra R9 P3: schema-61 migration with debug off skips frameAnchoring diagnostic enumeration.
        ns.defaults.profile = savedMainDefaultsR7
        ns.DEFAULTS_FINGERPRINT = savedFPR7
        local savedMigDebug = _G.QUI_MIGRATION_DEBUG
        _G.QUI_MIGRATION_DEBUG = false
        _G.QUI_MIGRATION_LOG = nil
        local s61Profile = {
            _schemaVersion = 61,
            buffBorders = { buffIconSize = 40 },
            frameAnchoring = setmetatable({}, {
                __index = function(_, k)
                    if k == "debuffFrame" then return nil end
                end,
            }),
        }
        Migrations.RunOnProfile(s61Profile)
        local hasPreMigDiag = false
        for _, line in ipairs(_G.QUI_MIGRATION_LOG or {}) do
            if type(line) == "string" and (line:find("faEntries=", 1, true) or line:find("pre-mig debuffFrame", 1, true)) then
                hasPreMigDiag = true
            end
        end
        _G.QUI_MIGRATION_DEBUG = savedMigDebug
        check("schema-61 RunOnProfile skips faEntries & debuffFrame diagnostic formatting when debug is off",
            not hasPreMigDiag and type(_G.QUI_MIGRATION_LOG) == "table" and #_G.QUI_MIGRATION_LOG >= 1)

        ns.defaults.profile = savedMainDefaultsR7
        ns.DEFAULTS_FINGERPRINT = savedFPR7
    end
end

if failures > 0 then
    io.stderr:write(("perf_02_defaults_test: %d failure(s)\n"):format(failures))
    os.exit(1)
end
print("perf_02_defaults_test: OK")
