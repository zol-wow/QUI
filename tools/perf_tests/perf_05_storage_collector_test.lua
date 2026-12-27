-- tools/perf_tests/perf_05_storage_collector_test.lua
-- Regression & performance verification suite for Optimization #05:
--   Storage Collector Staggered Startup, Combat Deferral & Event Gating.
-- Run: luajit tools/perf_tests/perf_05_storage_collector_test.lua
-- luacheck: globals QUI_StorageDB C_Container C_Bank C_Item C_CurrencyInfo C_AuctionHouse
-- luacheck: globals C_Reputation C_MajorFactions C_WeeklyRewards C_ChallengeMode C_MythicPlus
-- luacheck: globals C_Timer C_TooltipInfo Enum CreateFrame InCombatLockdown debugprofilestop
-- luacheck: globals RequestRaidInfo RequestTimePlayed GetProfessions GetProfessionInfo
-- luacheck: globals GetNumSavedInstances GetSavedInstanceInfo issecretvalue geterrorhandler
-- luacheck: globals ChatFrame1 NUM_CHAT_WINDOWS GetMoney GetGuildInfo time
local loader = dofile("tests/helpers/load_storage_data.lua")
local SecretSentinel = dofile("tests/helpers/secret_sentinel.lua")

local function MakeHarness(opts)
    opts = opts or {}
    QUI_StorageDB = nil
    loader.InstallBaseStubs()

    local inCombat = opts.inCombat or false
    local clockMS = 1000.0
    local timers = {}
    local raidInfoRequests = 0
    local timePlayedRequests = 0

    _G.InCombatLockdown = function() return inCombat end
    _G.debugprofilestop = function() return clockMS end
    _G.C_Timer = {
        After = function(delay, fn)
            timers[#timers + 1] = { delay = delay, fn = fn }
        end,
    }
    _G.RequestRaidInfo = function() raidInfoRequests = raidInfoRequests + 1 end
    _G.RequestTimePlayed = function() timePlayedRequests = timePlayedRequests + 1 end
    _G.NUM_CHAT_WINDOWS = 1
    local chatRegistered = { TIME_PLAYED_MSG = true }
    _G.ChatFrame1 = {
        IsEventRegistered = function(_, ev) return chatRegistered[ev] and true or false end,
        UnregisterEvent = function(_, ev) chatRegistered[ev] = nil end,
        RegisterEvent = function(_, ev) chatRegistered[ev] = true end,
    }
    _G.C_Container.GetContainerNumSlots = function() return 0 end
    _G.C_Container.GetContainerItemInfo = function() return nil end
    _G.C_Bank.FetchPurchasedBankTabData = function() return nil end
    _G.C_Bank.FetchBankLockedReason = function() return nil end
    _G.C_Bank.FetchDepositedMoney = function() return 0 end
    _G.C_Reputation = {
        GetNumFactions = function() return 0 end,
        GetFactionDataByIndex = function() return nil end,
        GetFactionDataByID = function() return nil end,
        ExpandFactionHeader = function() end,
        CollapseFactionHeader = function() end,
        IsMajorFaction = function() return false end,
        IsFactionParagon = function() return false end,
    }
    _G.GetProfessions = function() return nil end
    _G.GetNumSavedInstances = function() return 0 end
    _G.C_TooltipInfo = { GetBagItem = function() return nil end }
    _G.Enum.PlayerInteractionType = {
        Merchant = 5,
        GuildBanker = 10,
        MailInfo = 17,
        Banker = 8,
        CharacterBanker = 67,
        AccountBanker = 68,
    }

    local registered, unitRegistered, scripts = {}, {}, {}
    local setScriptCalls = {}
    local frame = {}
    function frame.RegisterEvent(_, ev) registered[ev] = true end
    function frame.UnregisterEvent(_, ev)
        registered[ev] = nil
        unitRegistered[ev] = nil
    end
    function frame.RegisterUnitEvent(_, ev, u1, u2)
        unitRegistered[ev] = { u1, u2 }
    end
    function frame.SetScript(_, which, fn)
        scripts[which] = fn
        if which == "OnUpdate" and fn ~= nil then
            setScriptCalls[#setScriptCalls + 1] = fn
        end
    end
    _G.CreateFrame = function() return frame end

    local ns = loader.LoadAll()
    if opts.altsSettings ~= nil then
        ns.Helpers = ns.Helpers or {}
        ns.Helpers.CreateDBGetter = function(key)
            if key == "alts" then
                return function() return opts.altsSettings end
            end
            return function() return nil end
        end
    end

    local loginCallback
    ns.WhenLoggedIn = function(fn) loginCallback = fn end
    local firstFrameQueue = {}
    ns.RunAfterFirstFrame = function(fn, delay)
        firstFrameQueue[#firstFrameQueue + 1] = { fn = fn, delay = delay }
    end

    local chunk
    if opts.instrumented then
        chunk = assert(SecretSentinel.LoadInstrumented("core/storage/collector.lua"))
    else
        chunk = assert(loadfile("core/storage/collector.lua"))
    end
    chunk("QUI", ns)

    local H
    H = {
        ns = ns,
        Storage = ns.Storage,
        frame = frame,
        registered = registered,
        unitRegistered = unitRegistered,
        scripts = scripts,
        setScriptCalls = setScriptCalls,
        firstFrameQueue = firstFrameQueue,
        timers = timers,
        chatRegistered = chatRegistered,
        login = function() loginCallback() end,
        runFirstFrame = function()
            for i = 1, #firstFrameQueue do
                firstFrameQueue[i].fn()
            end
        end,
        setCombat = function(v) inCombat = v end,
        advanceMS = function(ms) clockMS = clockMS + ms end,
        getTimeMS = function() return clockMS end,
        flushTimers = function()
            local batch = timers
            timers = {}
            H.timers = timers
            for i = 1, #batch do
                batch[i].fn()
            end
            return #batch
        end,
        getRaidInfoRequests = function() return raidInfoRequests end,
        getTimePlayedRequests = function() return timePlayedRequests end,
    }
    return H
end

-- =========================================================================
-- Test 1: Staggered startup (+1.0s delay), early login event registration &
--         dirty seeding, unit-scoped spec event, interaction-scoped events
--         unregistered at startup, and 1.5 ms startup frame budget.
-- =========================================================================
do
    -- 1a. Early interaction & FlushPending BEFORE +1.0s RunAfterFirstFrame
    local Hearly = MakeHarness()
    Hearly.login()
    assert(Hearly.registered["MAIL_SHOW"] == true,
           "MAIL_SHOW must register at login so early mailbox opens are never lost")
    assert(Hearly.registered["BAG_UPDATE"] == true,
           "BAG_UPDATE must register at login")
    assert(Hearly.scripts.OnUpdate == nil,
           "login itself must NOT immediately start scanning before +1.0s delay")
    Hearly.scripts.OnEvent(Hearly.frame, "MAIL_SHOW")
    assert(Hearly.registered["MAIL_INBOX_UPDATE"] == true,
           "early MAIL_SHOW before +1.0s must immediately acquire MAIL_INBOX_UPDATE")
    Hearly.scripts.OnEvent(Hearly.frame, "MAIL_CLOSED")
    Hearly.Storage.FlushPending("bags")
    Hearly.Storage.FlushPending("alts")
    local earlyRec = Hearly.Storage.Store.GetCurrentCharacter()
    assert(earlyRec and earlyRec.bags[0] ~= nil and earlyRec.details.level == 1,
           "early FlushPending('bags'/'alts') before +1.0s must populate seeded records")

    -- 1b. Full startup staggered drain under 1.5ms budget
    local H = MakeHarness()
    local Storage = H.Storage

    local drainLog = {}
    local frameRuns = {}
    local scannerNames = {
        "ScanBags", "ScanBank", "ScanGuild", "ScanMail", "ScanEquipped",
        "ScanCurrencies", "ScanAuctions", "ScanCharacter", "ScanProfessions",
        "RecipeLearning", "ScanReputations", "ScanWeeklies", "ScanLockouts",
    }
    for _, name in ipairs(scannerNames) do
        local mod = Storage[name]
        local realDrain = mod.Drain
        mod.Drain = function()
            H.advanceMS(1.0) -- simulate 1.0 ms per dirty scanner
            drainLog[#drainLog + 1] = name
            return realDrain()
        end
    end

    H.login()
    assert(#H.firstFrameQueue == 1, "startup must schedule one RunAfterFirstFrame callback")
    assert(H.firstFrameQueue[1].delay == 1.0,
           "startup delay must be staggered to 1.0s, got " .. tostring(H.firstFrameQueue[1].delay))

    H.runFirstFrame()

    -- PLAYER_SPECIALIZATION_CHANGED must use RegisterUnitEvent("player"), not RegisterEvent.
    assert(H.registered["PLAYER_SPECIALIZATION_CHANGED"] == nil,
           "PLAYER_SPECIALIZATION_CHANGED must NOT use unfiltered RegisterEvent")
    assert(H.unitRegistered["PLAYER_SPECIALIZATION_CHANGED"]
           and H.unitRegistered["PLAYER_SPECIALIZATION_CHANGED"][1] == "player",
           "PLAYER_SPECIALIZATION_CHANGED must use RegisterUnitEvent(..., 'player')")
    assert(H.registered["PLAYER_REGEN_ENABLED"] == true,
           "PLAYER_REGEN_ENABLED must register for post-combat flush")
    assert(H.registered["PLAYER_REGEN_DISABLED"] == nil,
           "PLAYER_REGEN_DISABLED must NOT register on collector")

    -- Interaction-scoped events must be unregistered at startup.
    local interactionScoped = {
        "BANKFRAME_CLOSED",
        "BANK_TABS_CHANGED",
        "BANK_TAB_SETTINGS_UPDATED",
        "PLAYERBANKSLOTS_CHANGED",
        "PLAYER_ACCOUNT_BANK_TAB_SLOTS_CHANGED",
        "GUILDBANKBAGSLOTS_CHANGED",
        "GUILDBANK_ITEM_LOCK_CHANGED",
        "GUILDBANK_UPDATE_TABS",
        "GUILDBANK_UPDATE_MONEY",
        "GUILDBANK_UPDATE_WITHDRAWMONEY",
        "MAIL_INBOX_UPDATE",
        "OWNED_AUCTIONS_UPDATED",
    }
    for _, ev in ipairs(interactionScoped) do
        assert(H.registered[ev] == nil, ev .. " must NOT be registered at startup")
    end

    -- Startup scan must spread across multiple frames under 1.5 ms startup budget.
    assert(H.scripts.OnUpdate ~= nil, "startup must arm OnUpdate")
    local frames = 0
    while H.scripts.OnUpdate do
        local before = #drainLog
        H.scripts.OnUpdate(H.frame)
        frames = frames + 1
        frameRuns[frames] = #drainLog - before
        assert(frameRuns[frames] >= 1, "each active drain frame must run at least 1 dirty scanner")
        assert(frameRuns[frames] <= 2,
               "startup 1.5ms budget with 1.0ms/scanner must run <= 2 scanners/frame, ran " .. frameRuns[frames])
        assert(frames < 20, "startup drain must terminate and park OnUpdate")
    end
    assert(frames >= 4, "startup scan of 8 dirty scanners must spread across >= 4 frames, took " .. frames)
    assert(#drainLog == 8, "only the 8 startup-dirty scanners should run (clean bank/guild/mail/AH/lockouts skipped), got " .. #drainLog)

    -- Zero closure allocations: every OnUpdate arm used the exact same function reference.
    assert(#H.setScriptCalls == 1, "startup multi-frame drain must arm OnUpdate once, got " .. #H.setScriptCalls)
end

-- =========================================================================
-- Test 2: Zero per-drain closure allocations & dirty-only skipping + 2.0ms OOC budget.
-- =========================================================================
do
    local H = MakeHarness()
    local Storage = H.Storage
    H.login()
    H.runFirstFrame()
    while H.scripts.OnUpdate do H.scripts.OnUpdate(H.frame) end

    local counts = {}
    local scannerNames = {
        "ScanBags", "ScanBank", "ScanGuild", "ScanMail", "ScanEquipped",
        "ScanCurrencies", "ScanAuctions", "ScanCharacter", "ScanProfessions",
        "RecipeLearning", "ScanReputations", "ScanWeeklies", "ScanLockouts",
    }
    for _, name in ipairs(scannerNames) do
        counts[name] = 0
        local mod = Storage[name]
        local realDrain = mod.Drain
        mod.Drain = function()
            counts[name] = counts[name] + 1
            H.advanceMS(1.2)
            return realDrain()
        end
    end

    -- Dirty ONLY ScanBags across 3 separate cycles -> identical OnUpdate closure pointer every time.
    local onUpdateFn = H.setScriptCalls[1]
    for cycle = 1, 3 do
        H.scripts.OnEvent(H.frame, "BAG_UPDATE", 0)
        H.scripts.OnEvent(H.frame, "BAG_UPDATE_DELAYED")
        assert(H.scripts.OnUpdate == onUpdateFn,
               "cycle " .. cycle .. " must reuse the exact same DrainStep function (zero closure alloc)")
        H.scripts.OnUpdate(H.frame)
        assert(H.scripts.OnUpdate == nil, "OnUpdate must park once ScanBags is clean")
    end
    assert(counts.ScanBags == 3, "ScanBags must run 3 times, got " .. counts.ScanBags)
    for _, name in ipairs(scannerNames) do
        if name ~= "ScanBags" and name ~= "RecipeLearning" then
            assert(counts[name] == 0, name .. " was clean and must NOT be called, got " .. counts[name])
        end
    end

    -- Multi-scanner OOC 2.0ms budget: dirty 4 scanners (1.2ms each) -> 2 frames of 2 scanners.
    H.scripts.OnEvent(H.frame, "PLAYER_EQUIPMENT_CHANGED", 1)
    H.scripts.OnEvent(H.frame, "CURRENCY_DISPLAY_UPDATE", 3008)
    H.scripts.OnEvent(H.frame, "PLAYER_XP_UPDATE")
    H.scripts.OnEvent(H.frame, "WEEKLY_REWARDS_UPDATE")
    assert(H.scripts.OnUpdate == onUpdateFn, "must reuse DrainStep")
    H.scripts.OnUpdate(H.frame)
    assert(H.scripts.OnUpdate == onUpdateFn, "must yield after 2.4ms >= 2.0ms OOC budget")
    H.scripts.OnUpdate(H.frame)
    assert(H.scripts.OnUpdate == nil, "second frame must finish remaining 2 scanners and park")
    assert(counts.ScanEquipped == 1 and counts.ScanCurrencies == 1
           and counts.ScanCharacter == 1 and counts.ScanWeeklies == 1,
           "all 4 dirtied scanners must drain exactly once across the 2 frames")
end

-- =========================================================================
-- Test 3: Combat deferral, request-scoped TakePending item-load deferral,
--         budgeted post-combat replay, reentrant combat bag drain, and
--         postCombatTimerPending enforcement.
-- =========================================================================
do
    local H = MakeHarness()
    local Storage = H.Storage
    H.login()
    H.runFirstFrame()
    while H.scripts.OnUpdate do H.scripts.OnUpdate(H.frame) end
    H.flushTimers()

    local ran = {}
    local reenterBagOnce = false
    for _, name in ipairs({ "ScanBags", "ScanEquipped", "ScanCurrencies", "ScanCharacter", "ScanWeeklies", "ScanLockouts", "RecipeLearning" }) do
        ran[name] = 0
        local mod = Storage[name]
        local realDrain = mod.Drain
        mod.Drain = function()
            ran[name] = ran[name] + 1
            if name == "ScanBags" and reenterBagOnce then
                reenterBagOnce = false
                -- Reentrant bag dirty while draining ScanBags in combat -> must keep OnUpdate armed
                H.scripts.OnEvent(H.frame, "BAG_UPDATE", 2)
                H.scripts.OnEvent(H.frame, "BAG_UPDATE_DELAYED")
            end
            return realDrain()
        end
    end

    -- Enter combat with NO live bag consumer shown.
    Storage.SetLiveBagConsumer(false)
    H.setCombat(true)

    -- Register request-scoped item-load callbacks (and fire an unrelated global ID 77777).
    local cb1Calls, cb2Calls, cbNewCalls = 0, 0, 0
    local cb1Success, cb2Success
    Storage.ItemInfo.RequestLoad(19019, function(_, ok)
        cb1Calls = cb1Calls + 1
        cb1Success = ok
        H.advanceMS(1.5)
    end)
    Storage.ItemInfo.RequestLoad(20001, function(_, ok)
        cb2Calls = cb2Calls + 1
        cb2Success = ok
        H.advanceMS(1.5)
    end)

    H.scripts.OnEvent(H.frame, "BAG_UPDATE", 0)
    H.scripts.OnEvent(H.frame, "BAG_UPDATE_DELAYED")
    H.scripts.OnEvent(H.frame, "PLAYER_EQUIPMENT_CHANGED", 16)
    H.scripts.OnEvent(H.frame, "CURRENCY_DISPLAY_UPDATE", 3008)
    H.scripts.OnEvent(H.frame, "PLAYER_XP_UPDATE")
    H.scripts.OnEvent(H.frame, "WEEKLY_REWARDS_UPDATE")
    H.scripts.OnEvent(H.frame, "BOSS_KILL")
    H.scripts.OnEvent(H.frame, "ITEM_DATA_LOAD_RESULT", 19019, true)
    H.scripts.OnEvent(H.frame, "ITEM_DATA_LOAD_RESULT", 77777, true) -- unrelated global item ID
    H.scripts.OnEvent(H.frame, "ITEM_DATA_LOAD_RESULT", 20001, false)

    -- Register a NEW request for 19019 AFTER the old 19019 result was deferred:
    -- the older deferred result MUST NOT consume this newer request!
    Storage.ItemInfo.RequestLoad(19019, function()
        cbNewCalls = cbNewCalls + 1
    end)

    assert(H.scripts.OnUpdate == nil, "combat with closed bags must NOT schedule OnUpdate")
    assert(cb1Calls == 0 and cb2Calls == 0 and cbNewCalls == 0,
           "ITEM_DATA_LOAD_RESULT callbacks must defer during combat when bag window is closed")
    for k, v in pairs(ran) do
        assert(v == 0, k .. " must NOT drain in combat with bags closed, ran " .. v)
    end

    -- Leave combat: PLAYER_REGEN_ENABLED schedules 0.05s post-combat delay (not immediate spike!).
    H.setCombat(false)
    H.scripts.OnEvent(H.frame, "PLAYER_REGEN_ENABLED")
    assert(H.scripts.OnUpdate == nil, "PLAYER_REGEN_ENABLED must defer flush via C_Timer.After, not run immediately")
    assert(#H.timers == 1 and H.timers[1].delay == 0.05,
           "PLAYER_REGEN_ENABLED must schedule 0.05s post-combat delay timer")

    -- While postCombatTimerPending is true, a new non-bag event AND an ITEM_DATA_LOAD_RESULT
    -- (with bags closed) must NOT bypass the 0.05s delay!
    local postWindowItemCalled = false
    Storage.ItemInfo.RequestLoad(31337, function() postWindowItemCalled = true end)
    H.scripts.OnEvent(H.frame, "PLAYER_XP_UPDATE")
    H.scripts.OnEvent(H.frame, "ITEM_DATA_LOAD_RESULT", 31337, true)
    assert(H.scripts.OnUpdate == nil,
           "non-bag event during postCombatTimerPending window must NOT bypass 0.05s delay")
    assert(not postWindowItemCalled,
           "ITEM_DATA_LOAD_RESULT during postCombatTimerPending window with bags closed must defer")

    -- Chain-pull check: if combat restarts before the 0.05s timer fires, it re-defers cleanly!
    H.setCombat(true)
    H.flushTimers()
    assert(H.scripts.OnUpdate == nil, "re-entering combat before post-combat timer must re-defer")
    assert(ran.ScanCurrencies == 0 and cb1Calls == 0, "re-entering combat must keep non-bag work deferred")

    -- Leave combat again -> timer fires while OOC -> item loads flush under 2.0ms budget across frames!
    H.setCombat(false)
    H.scripts.OnEvent(H.frame, "PLAYER_REGEN_ENABLED")
    assert(#H.timers == 1, "second PLAYER_REGEN_ENABLED must re-arm post-combat timer")
    H.flushTimers()
    assert(H.scripts.OnUpdate ~= nil, "post-combat flush must arm budgeted DrainStep")
    -- Frame 1 runs cb1 (1.5ms) + cb2 (1.5ms = 3.0ms >= 2.0ms budget) and yields BEFORE running scanners or runs bounded batch.
    H.scripts.OnUpdate(H.frame)
    assert(cb1Calls == 1 and cb1Success == true, "older deferred 19019 callback must run")
    assert(cbNewCalls == 0, "older deferred 19019 result must NOT consume newer RequestLoad(19019)")
    while H.scripts.OnUpdate do H.scripts.OnUpdate(H.frame) end
    assert(cb2Calls == 1 and cb2Success == false, "deferred 20001 callback must run with false status")
    assert(postWindowItemCalled, "ITEM_DATA_LOAD_RESULT deferred during postCombatTimerPending must replay after timer")
    assert(cbNewCalls == 0, "newer RequestLoad(19019) must remain pending until its own ITEM_DATA_LOAD_RESULT")
    assert(ran.ScanBags == 1 and ran.ScanEquipped == 1 and ran.ScanCurrencies == 1
           and ran.ScanCharacter == 1 and ran.ScanWeeklies == 1 and ran.ScanLockouts == 1,
           "all combat-deferred scanners must drain after combat ends")

    -- Per-callback budget yielding: 10 callbacks sharing ONE item ID (1.5ms each) must spread across frames!
    H.setCombat(true)
    Storage.SetLiveBagConsumer(false)
    local sharedRan = 0
    for _ = 1, 10 do
        Storage.ItemInfo.RequestLoad(88888, function()
            sharedRan = sharedRan + 1
            H.advanceMS(1.5)
        end)
    end
    H.scripts.OnEvent(H.frame, "ITEM_DATA_LOAD_RESULT", 88888, true)
    H.setCombat(false)
    H.scripts.OnEvent(H.frame, "PLAYER_REGEN_ENABLED")
    H.flushTimers()
    local sharedFrames = 0
    while H.scripts.OnUpdate do
        local before = sharedRan
        H.scripts.OnUpdate(H.frame)
        sharedFrames = sharedFrames + 1
        local ranThisFrame = sharedRan - before
        assert(ranThisFrame <= 2,
               "shared-item callbacks must yield per-callback under 2.0ms budget, ran " .. ranThisFrame)
        assert(sharedFrames < 20, "shared-item budgeted replay must terminate")
    end
    assert(sharedRan == 10 and sharedFrames >= 5,
           ("10 x 1.5ms callbacks sharing 1 item ID must run across >=5 frames (ran=%d frames=%d)"):format(sharedRan, sharedFrames))

    -- Final deferred callback exhausting budget must yield BEFORE starting a dirty scanner in the same frame!
    H.setCombat(true)
    Storage.SetLiveBagConsumer(false)
    local finalCbRan = 0
    for _ = 1, 2 do
        Storage.ItemInfo.RequestLoad(88889, function()
            finalCbRan = finalCbRan + 1
            H.advanceMS(1.0)
        end)
    end
    H.scripts.OnEvent(H.frame, "ITEM_DATA_LOAD_RESULT", 88889, true)
    H.scripts.OnEvent(H.frame, "BAG_UPDATE", 0)
    H.setCombat(false)
    H.scripts.OnEvent(H.frame, "PLAYER_REGEN_ENABLED")
    H.flushTimers()
    local bagsBeforeFinalCb = ran.ScanBags
    H.scripts.OnUpdate(H.frame)
    assert(finalCbRan == 2, "both 1.0ms callbacks must complete in frame 1")
    assert(ran.ScanBags == bagsBeforeFinalCb,
           "exhausting budget on final deferred callback must yield BEFORE running ScanBags in the same frame")
    assert(H.scripts.OnUpdate ~= nil, "OnUpdate must remain armed to run ScanBags on next frame")
    H.scripts.OnUpdate(H.frame)
    assert(ran.ScanBags == bagsBeforeFinalCb + 1, "ScanBags must run on the following frame after callback budget yield")
    while H.scripts.OnUpdate do H.scripts.OnUpdate(H.frame) end

    -- Now deliver the new 19019 result -> invokes cbNewCalls
    H.scripts.OnEvent(H.frame, "ITEM_DATA_LOAD_RESULT", 19019, true)
    assert(cbNewCalls == 1, "newer RequestLoad(19019) must fire on its own ITEM_DATA_LOAD_RESULT")

    -- Live bag consumer during combat: drains ScanBags only, forwards ITEM_DATA_LOAD_RESULT,
    -- and keeps OnUpdate armed across reentrant bag dirties!
    H.setCombat(true)
    Storage.SetLiveBagConsumer(true)
    reenterBagOnce = true
    H.scripts.OnEvent(H.frame, "BAG_UPDATE", 0)
    H.scripts.OnEvent(H.frame, "BAG_UPDATE_DELAYED")
    H.scripts.OnEvent(H.frame, "CURRENCY_DISPLAY_UPDATE", 3009)
    assert(H.scripts.OnUpdate ~= nil, "live bag window in combat must schedule ScanBags")
    local bagsBeforeLive = ran.ScanBags
    H.scripts.OnUpdate(H.frame)
    assert(ran.ScanBags == bagsBeforeLive + 1, "first combat tick must drain ScanBags")
    assert(H.scripts.OnUpdate ~= nil, "reentrant bag dirty during combat DrainStep must keep OnUpdate armed")
    H.scripts.OnUpdate(H.frame)
    assert(ran.ScanBags == bagsBeforeLive + 2, "second combat tick must drain reentrantly dirtied ScanBags")
    assert(H.scripts.OnUpdate == nil, "OnUpdate must park once combat ScanBags is clean")
    assert(ran.ScanCurrencies == 1, "non-bag scanners must remain deferred during combat")

    local immediateLiveCalled = false
    Storage.ItemInfo.RequestLoad(55555, function() immediateLiveCalled = true end)
    H.scripts.OnEvent(H.frame, "ITEM_DATA_LOAD_RESULT", 55555, true)
    assert(immediateLiveCalled, "ITEM_DATA_LOAD_RESULT must forward immediately when live bag window is shown")

    -- Clean up combat state
    Storage.SetLiveBagConsumer(false)
    H.setCombat(false)
    H.scripts.OnEvent(H.frame, "PLAYER_REGEN_ENABLED")
    H.flushTimers()
    while H.scripts.OnUpdate do H.scripts.OnUpdate(H.frame) end
end

-- =========================================================================
-- Test 4: Interaction-scoped bank / guild / mail / AH events register on
--         open, unregister on close, flush-before-close during combat, and
--         clear stale dirty flags across sessions.
-- =========================================================================
do
    local H = MakeHarness()
    local Storage = H.Storage
    H.login()
    H.runFirstFrame()
    while H.scripts.OnUpdate do H.scripts.OnUpdate(H.frame) end

    -- Bank: BANKFRAME_OPENED -> BANKFRAME_CLOSED
    local bankEvents = {
        "BANKFRAME_CLOSED", "BANK_TABS_CHANGED", "BANK_TAB_SETTINGS_UPDATED",
        "PLAYERBANKSLOTS_CHANGED", "PLAYER_ACCOUNT_BANK_TAB_SLOTS_CHANGED",
    }
    for _, ev in ipairs(bankEvents) do assert(not H.registered[ev], ev .. " must start unregistered") end
    H.scripts.OnEvent(H.frame, "BANKFRAME_OPENED")
    for _, ev in ipairs(bankEvents) do assert(H.registered[ev], ev .. " must register on BANKFRAME_OPENED") end
    H.scripts.OnEvent(H.frame, "BANKFRAME_CLOSED")
    for _, ev in ipairs(bankEvents) do assert(not H.registered[ev], ev .. " must unregister on BANKFRAME_CLOSED") end

    -- Bank via PlayerInteractionType (AccountBanker)
    H.scripts.OnEvent(H.frame, "PLAYER_INTERACTION_MANAGER_FRAME_SHOW", Enum.PlayerInteractionType.AccountBanker)
    for _, ev in ipairs(bankEvents) do assert(H.registered[ev], ev .. " must register on AccountBanker SHOW") end
    H.scripts.OnEvent(H.frame, "PLAYER_INTERACTION_MANAGER_FRAME_HIDE", Enum.PlayerInteractionType.AccountBanker)
    for _, ev in ipairs(bankEvents) do assert(not H.registered[ev], ev .. " must unregister on AccountBanker HIDE") end

    -- Guild bank: legacy & interaction edges
    local guildEvents = {
        "GUILDBANKBAGSLOTS_CHANGED", "GUILDBANK_ITEM_LOCK_CHANGED",
        "GUILDBANK_UPDATE_TABS", "GUILDBANK_UPDATE_MONEY", "GUILDBANK_UPDATE_WITHDRAWMONEY",
    }
    for _, ev in ipairs(guildEvents) do assert(not H.registered[ev], ev .. " must start unregistered") end
    H.scripts.OnEvent(H.frame, "GUILDBANKFRAME_OPENED")
    for _, ev in ipairs(guildEvents) do assert(H.registered[ev], ev .. " must register on GUILDBANKFRAME_OPENED") end
    H.scripts.OnEvent(H.frame, "GUILDBANKFRAME_CLOSED")
    for _, ev in ipairs(guildEvents) do assert(not H.registered[ev], ev .. " must unregister on GUILDBANKFRAME_CLOSED") end

    H.scripts.OnEvent(H.frame, "PLAYER_INTERACTION_MANAGER_FRAME_SHOW", Enum.PlayerInteractionType.GuildBanker)
    for _, ev in ipairs(guildEvents) do assert(H.registered[ev], ev .. " must register on GuildBanker SHOW") end
    H.scripts.OnEvent(H.frame, "PLAYER_INTERACTION_MANAGER_FRAME_HIDE", Enum.PlayerInteractionType.GuildBanker)
    for _, ev in ipairs(guildEvents) do assert(not H.registered[ev], ev .. " must unregister on GuildBanker HIDE") end

    -- Mail
    assert(not H.registered["MAIL_INBOX_UPDATE"], "MAIL_INBOX_UPDATE must start unregistered")
    H.scripts.OnEvent(H.frame, "MAIL_SHOW")
    assert(H.registered["MAIL_INBOX_UPDATE"], "MAIL_INBOX_UPDATE must register on MAIL_SHOW")
    H.scripts.OnEvent(H.frame, "MAIL_CLOSED")
    assert(not H.registered["MAIL_INBOX_UPDATE"], "MAIL_INBOX_UPDATE must unregister on MAIL_CLOSED")

    -- Auction House
    assert(not H.registered["OWNED_AUCTIONS_UPDATED"], "OWNED_AUCTIONS_UPDATED must start unregistered")
    H.scripts.OnEvent(H.frame, "AUCTION_HOUSE_SHOW")
    assert(H.registered["OWNED_AUCTIONS_UPDATED"], "OWNED_AUCTIONS_UPDATED must register on AUCTION_HOUSE_SHOW")
    H.scripts.OnEvent(H.frame, "AUCTION_HOUSE_CLOSED")
    assert(not H.registered["OWNED_AUCTIONS_UPDATED"], "OWNED_AUCTIONS_UPDATED must unregister on AUCTION_HOUSE_CLOSED")

    -- Combat interaction sessions: open -> update -> close during combat MUST flush before closing!
    local combatCounts = { ScanMail = 0, ScanAuctions = 0, ScanGuild = 0, ScanBank = 0 }
    for name in pairs(combatCounts) do
        local mod = Storage[name]
        local realDrain = mod.Drain
        mod.Drain = function()
            combatCounts[name] = combatCounts[name] + 1
            return realDrain()
        end
    end

    H.setCombat(true)
    H.scripts.OnEvent(H.frame, "MAIL_SHOW")
    H.scripts.OnEvent(H.frame, "MAIL_INBOX_UPDATE")
    H.scripts.OnEvent(H.frame, "MAIL_CLOSED")
    assert(combatCounts.ScanMail == 1, "combat mail session must flush before MAIL_CLOSED")

    H.scripts.OnEvent(H.frame, "AUCTION_HOUSE_SHOW")
    H.scripts.OnEvent(H.frame, "OWNED_AUCTIONS_UPDATED")
    H.scripts.OnEvent(H.frame, "AUCTION_HOUSE_CLOSED")
    assert(combatCounts.ScanAuctions == 1, "combat AH session must flush before AUCTION_HOUSE_CLOSED")

    -- Reopen AH cleanly without OWNED_AUCTIONS_UPDATED: must NOT report dirty or drain stale work
    H.setCombat(false)
    H.scripts.OnEvent(H.frame, "AUCTION_HOUSE_SHOW")
    assert(not Storage.ScanAuctions.IsDirty(), "reopening AH must start clean with no stale dirty flag")
    H.scripts.OnEvent(H.frame, "AUCTION_HOUSE_CLOSED")
    assert(combatCounts.ScanAuctions == 1, "closing clean AH session must not trigger redundant ScanAuctions")

    H.setCombat(true)
    H.scripts.OnEvent(H.frame, "GUILDBANKFRAME_OPENED")
    H.scripts.OnEvent(H.frame, "GUILDBANKBAGSLOTS_CHANGED")
    H.scripts.OnEvent(H.frame, "GUILDBANKFRAME_CLOSED")
    assert(combatCounts.ScanGuild == 1, "combat guild bank session must flush before GUILDBANKFRAME_CLOSED")

    -- Duplicate guild-bank open events (interaction SHOW -> slot update -> legacy OPENED -> close)
    -- MUST be idempotent and NOT discard pending guild tab updates!
    H.scripts.OnEvent(H.frame, "PLAYER_INTERACTION_MANAGER_FRAME_SHOW", Enum.PlayerInteractionType.GuildBanker)
    H.scripts.OnEvent(H.frame, "GUILDBANKBAGSLOTS_CHANGED")
    H.scripts.OnEvent(H.frame, "GUILDBANKFRAME_OPENED")
    H.scripts.OnEvent(H.frame, "GUILDBANKFRAME_CLOSED")
    assert(combatCounts.ScanGuild == 2,
           "duplicate GUILDBANKFRAME_OPENED after GuildBanker SHOW must NOT discard dirty guild update")

    H.scripts.OnEvent(H.frame, "BANKFRAME_OPENED")
    H.scripts.OnEvent(H.frame, "PLAYERBANKSLOTS_CHANGED")
    H.scripts.OnEvent(H.frame, "BANKFRAME_CLOSED")
    assert(combatCounts.ScanBank == 1, "combat bank session must flush before BANKFRAME_CLOSED")
end

-- =========================================================================
-- Test 5: alts.enabled & individual scanner toggles gate events, startup
--         requests, and scanners; RefreshAltsEvents toggles & backfills live.
-- =========================================================================
do
    local altsSettings = { enabled = false, scanners = { reputations = true, weeklies = true, lockouts = true } }
    local H = MakeHarness({ altsSettings = altsSettings })
    local Storage = H.Storage

    local profDrains, repDrains, weekDrains, lockDrains = 0, 0, 0, 0
    local realProf, realRep, realWeek, realLock =
        Storage.ScanProfessions.Drain, Storage.ScanReputations.Drain,
        Storage.ScanWeeklies.Drain, Storage.ScanLockouts.Drain
    Storage.ScanProfessions.Drain = function() profDrains = profDrains + 1; return realProf() end
    Storage.ScanReputations.Drain = function() repDrains = repDrains + 1; return realRep() end
    Storage.ScanWeeklies.Drain = function() weekDrains = weekDrains + 1; return realWeek() end
    Storage.ScanLockouts.Drain = function() lockDrains = lockDrains + 1; return realLock() end

    H.login()
    H.runFirstFrame()
    while H.scripts.OnUpdate do H.scripts.OnUpdate(H.frame) end

    assert(H.getTimePlayedRequests() == 0, "SilentRequestTimePlayed must be skipped when alts is disabled")
    assert(H.getRaidInfoRequests() == 0, "RequestRaidInfo must be skipped when alts is disabled")
    assert(profDrains == 0 and repDrains == 0 and weekDrains == 0 and lockDrains == 0,
           "alts-only scanners must not run when alts.enabled == false")

    local altsOnly = {
        "TIME_PLAYED_MSG", "WEEKLY_REWARDS_UPDATE", "CHALLENGE_MODE_COMPLETED",
        "CHALLENGE_MODE_MAPS_UPDATE", "MYTHIC_PLUS_CURRENT_AFFIX_UPDATE",
        "UPDATE_INSTANCE_INFO", "BOSS_KILL",
    }
    for _, ev in ipairs(altsOnly) do
        assert(not H.registered[ev], ev .. " must not register when alts.enabled == false")
    end

    -- Core character/bags/currencies still ran so QUI_Bags and alts_data datatext stay accurate.
    local rec = Storage.Store.GetCurrentCharacter()
    assert(rec and rec.bags[0] ~= nil and rec.details.level == 1,
           "core bag & character storage must remain populated when alts UI is disabled")

    -- Re-enabling alts live via RefreshAltsEvents registers events, seeds backfill, and drains!
    altsSettings.enabled = true
    Storage.RefreshAltsEvents()
    for _, ev in ipairs(altsOnly) do
        assert(H.registered[ev], ev .. " must register after alts enabled + RefreshAltsEvents()")
    end
    assert(H.getTimePlayedRequests() == 1, "re-enabling alts must request time played")
    assert(H.getRaidInfoRequests() == 1, "re-enabling lockouts must call RequestRaidInfo")
    assert(H.scripts.OnUpdate ~= nil, "re-enabling optional scanners must schedule backfill drain")
    while H.scripts.OnUpdate do H.scripts.OnUpdate(H.frame) end
    assert(profDrains == 1 and repDrains == 1 and weekDrains == 1 and lockDrains == 1,
           "re-enabling alts must backfill all 4 optional scanners")

    -- Individual scanner toggle: disable lockouts -> unregisters lockout events & skips scan
    altsSettings.scanners.lockouts = false
    Storage.RefreshAltsEvents()
    assert(not H.registered["UPDATE_INSTANCE_INFO"] and not H.registered["BOSS_KILL"],
           "disabling lockouts scanner must unregister lockout events")
    altsSettings.scanners.lockouts = true
    Storage.RefreshAltsEvents()
    assert(H.registered["UPDATE_INSTANCE_INFO"] and H.registered["BOSS_KILL"],
           "re-enabling lockouts scanner must re-register lockout events")
    assert(H.getRaidInfoRequests() == 2, "re-enabling lockouts scanner must call RequestRaidInfo again")
    while H.scripts.OnUpdate do H.scripts.OnUpdate(H.frame) end
    assert(lockDrains == 2, "re-enabling lockouts scanner must backfill ScanLockouts")

    -- Shared QUI_Modules notification ("moduleFlag_alts") from Modules page syncs events & backfills!
    local Hmod = MakeHarness({ altsSettings = { enabled = false, scanners = { reputations = true, weeklies = true, lockouts = true } } })
    local modSubs = {}
    Hmod.ns.QUI_Modules = {
        Subscribe = function(_, id, fn) modSubs[id] = fn; return id end,
    }
    -- Re-trigger login so collector subscribes to QUI_Modules
    Hmod.login()
    Hmod.runFirstFrame()
    while Hmod.scripts.OnUpdate do Hmod.scripts.OnUpdate(Hmod.frame) end
    assert(type(modSubs["moduleFlag_alts"]) == "function",
           "collector must subscribe to QUI_Modules 'moduleFlag_alts'")
    assert(not Hmod.registered["WEEKLY_REWARDS_UPDATE"], "precondition: weeklies unregistered while alts disabled")
    Hmod.ns.Helpers.CreateDBGetter("alts")().enabled = true
    modSubs["moduleFlag_alts"]("moduleFlag_alts")
    assert(Hmod.registered["WEEKLY_REWARDS_UPDATE"] and Hmod.registered["UPDATE_INSTANCE_INFO"],
           "moduleFlag_alts notification must register alts scanner events")
    assert(Hmod.getRaidInfoRequests() == 1 and Hmod.getTimePlayedRequests() == 1,
           "moduleFlag_alts notification must trigger RequestRaidInfo and SilentRequestTimePlayed backfill")
end

-- =========================================================================
-- Test 6: FlushPending (bags / alts) & PLAYER_LOGOUT error-resilient persistence.
-- =========================================================================
do
    local H = MakeHarness()
    local Storage = H.Storage
    H.login()
    H.runFirstFrame()
    while H.scripts.OnUpdate do H.scripts.OnUpdate(H.frame) end

    -- Dirty bags & character in combat (closed bags) -> FlushPending("bags") in combat flushes bags ONLY.
    H.setCombat(true)
    Storage.SetLiveBagConsumer(false)
    local bagsDrained, charDrained = 0, 0
    local throwOnNextBagDrain = false
    local realBags, realChar = Storage.ScanBags.Drain, Storage.ScanCharacter.Drain
    Storage.ScanBags.Drain = function()
        bagsDrained = bagsDrained + 1
        if throwOnNextBagDrain then
            throwOnNextBagDrain = false
            error("simulated logout scanner failure")
        end
        return realBags()
    end
    Storage.ScanCharacter.Drain = function() charDrained = charDrained + 1; return realChar() end

    H.scripts.OnEvent(H.frame, "BAG_UPDATE", 0)
    H.scripts.OnEvent(H.frame, "PLAYER_XP_UPDATE")
    Storage.FlushPending("bags")
    assert(bagsDrained == 1 and charDrained == 0,
           "FlushPending('bags') in combat must flush ScanBags only")

    -- Leave combat -> FlushPending("alts") flushes remaining dirty ScanCharacter immediately.
    H.setCombat(false)
    Storage.FlushPending("alts")
    assert(charDrained == 1, "FlushPending('alts') out of combat must immediately flush dirty ScanCharacter")

    -- PLAYER_LOGOUT with a throwing ScanBags must STILL stamp lastSeen, restore chat frames,
    -- flush remaining dirty ScanCharacter, and park OnUpdate!
    local handledLogoutErrors = 0
    local origGEH = _G.geterrorhandler
    _G.geterrorhandler = function()
        return function() handledLogoutErrors = handledLogoutErrors + 1 end
    end
    throwOnNextBagDrain = true
    H.scripts.OnEvent(H.frame, "BAG_UPDATE", 0)
    H.scripts.OnEvent(H.frame, "PLAYER_XP_UPDATE")
    local rec = Storage.Store.GetCurrentCharacter()
    rec.details.lastSeen = nil
    H.scripts.OnEvent(H.frame, "PLAYER_LOGOUT")
    _G.geterrorhandler = origGEH
    assert(handledLogoutErrors == 1, "throwing logout scanner error must route to errorhandler")
    assert(charDrained == 2, "PLAYER_LOGOUT must still flush ScanCharacter after earlier scanner throws")
    assert(type(rec.details.lastSeen) == "number", "PLAYER_LOGOUT must stamp lastSeen even on scanner error")
    assert(H.scripts.OnUpdate == nil, "PLAYER_LOGOUT must park OnUpdate")
    assert(H.chatRegistered.TIME_PLAYED_MSG == true, "PLAYER_LOGOUT must restore silenced chat frames")
end

-- =========================================================================
-- Test 7: Midnight 12.x secret-value safety (REAL instrumented SecretSentinel).
-- =========================================================================
do
    local restoreSecretStub = SecretSentinel.InstallSecretStub()
    local H = MakeHarness({ instrumented = true })
    local Storage = H.Storage
    H.login()
    H.runFirstFrame()
    while H.scripts.OnUpdate do H.scripts.OnUpdate(H.frame) end

    local leaked = nil
    local function assertNotSecret(tag, v)
        if _G.issecretvalue(v) then
            leaked = tag
        end
    end

    -- Wrap scanner/ItemInfo entry points to guarantee no secret payload ever leaks past collector.lua
    local origBagMark = Storage.ScanBags.MarkDirty
    Storage.ScanBags.MarkDirty = function(bagID)
        assertNotSecret("ScanBags.MarkDirty", bagID)
        return origBagMark(bagID)
    end
    local origEquipMark = Storage.ScanEquipped.MarkDirty
    Storage.ScanEquipped.MarkDirty = function(slot)
        assertNotSecret("ScanEquipped.MarkDirty", slot)
        return origEquipMark(slot)
    end
    local origCurrUpdate = Storage.ScanCurrencies.OnDisplayUpdate
    Storage.ScanCurrencies.OnDisplayUpdate = function(id)
        assertNotSecret("ScanCurrencies.OnDisplayUpdate", id)
        return origCurrUpdate(id)
    end
    local origRepChanged = Storage.ScanReputations.OnFactionStandingChanged
    Storage.ScanReputations.OnFactionStandingChanged = function(id)
        assertNotSecret("ScanReputations.OnFactionStandingChanged", id)
        return origRepChanged(id)
    end
    local origTimePlayed = Storage.ScanCharacter.OnTimePlayed
    Storage.ScanCharacter.OnTimePlayed = function(total, level)
        assertNotSecret("ScanCharacter.OnTimePlayed(total)", total)
        assertNotSecret("ScanCharacter.OnTimePlayed(level)", level)
        return origTimePlayed(total, level)
    end
    local origItemResult = Storage.ItemInfo.OnItemDataLoadResult
    Storage.ItemInfo.OnItemDataLoadResult = function(id, ok)
        assertNotSecret("ItemInfo.OnItemDataLoadResult(id)", id)
        assertNotSecret("ItemInfo.OnItemDataLoadResult(ok)", ok)
        return origItemResult(id, ok)
    end
    local origTakePending = Storage.ItemInfo.TakePending
    Storage.ItemInfo.TakePending = function(id)
        assertNotSecret("ItemInfo.TakePending", id)
        return origTakePending(id)
    end

    local s = function() return SecretSentinel.MakeSecretSentinel() end
    -- Out of combat
    H.scripts.OnEvent(H.frame, "BAG_UPDATE", s())
    H.scripts.OnEvent(H.frame, "ITEM_DATA_LOAD_RESULT", s(), true)
    H.scripts.OnEvent(H.frame, "ITEM_DATA_LOAD_RESULT", 12345, s())
    H.scripts.OnEvent(H.frame, "PLAYER_INTERACTION_MANAGER_FRAME_SHOW", s())
    H.scripts.OnEvent(H.frame, "PLAYER_INTERACTION_MANAGER_FRAME_HIDE", s())
    H.scripts.OnEvent(H.frame, "PLAYER_EQUIPMENT_CHANGED", s())
    H.scripts.OnEvent(H.frame, "CURRENCY_DISPLAY_UPDATE", s())
    H.scripts.OnEvent(H.frame, "PLAYER_SPECIALIZATION_CHANGED", s())
    H.scripts.OnEvent(H.frame, "TIME_PLAYED_MSG", s(), 100)
    H.scripts.OnEvent(H.frame, "TIME_PLAYED_MSG", 100, s())
    H.scripts.OnEvent(H.frame, "FACTION_STANDING_CHANGED", s())
    H.scripts.OnEvent(H.frame, "MAJOR_FACTION_RENOWN_LEVEL_CHANGED", s())
    -- In combat (tests deferred ITEM_DATA_LOAD_RESULT path too)
    H.setCombat(true)
    H.scripts.OnEvent(H.frame, "ITEM_DATA_LOAD_RESULT", s(), true)
    H.scripts.OnEvent(H.frame, "ITEM_DATA_LOAD_RESULT", 12345, s())
    H.setCombat(false)
    while H.scripts.OnUpdate do H.scripts.OnUpdate(H.frame) end

    assert(leaked == nil, "secret value leaked to scanner/API: " .. tostring(leaked))
    SecretSentinel.RestoreSecretStub(restoreSecretStub)
end

-- =========================================================================
-- Test 8: QUI_Bags BagWindow live-consumer (including UIParent Alt+Z IsVisible)
--         & alts_providers runtime toggle wiring.
-- =========================================================================
do
    local src = assert(io.open("QUI_Bags/bags/views/bag_window.lua", "rb")):read("*a")
    assert(src:find("Storage.SetLiveBagConsumer", 1, true),
           "bag_window.lua must wire Storage.SetLiveBagConsumer")
    assert(src:find('Storage.FlushPending("bags")', 1, true),
           "bag_window.lua must flush pending bag data on show/focus/live-switch")
    assert(src:find("function BagWindow.IsLiveShown()", 1, true),
           "bag_window.lua must expose BagWindow.IsLiveShown()")
    assert(src:find("IsVisible", 1, true),
           "bag_window.lua must check IsVisible() so UIParent Alt+Z hide/show stays accurate")
    assert(src:find('HookScript("OnShow"', 1, true),
           "bag_window.lua must hook OnShow to re-sync live bag consumer after UIParent re-show")

    local altsWinSrc = assert(io.open("modules/alts/views/window.lua", "rb")):read("*a")
    assert(altsWinSrc:find('FlushPending("alts")', 1, true),
           "alts window.lua must flush pending storage on open")

    local altsSrc = assert(io.open("modules/alts/alts.lua", "rb")):read("*a")
    assert(altsSrc:find("RefreshAltsEvents", 1, true),
           "alts.lua must sync alts collector event subscriptions on Refresh()")

    local altsProvSrc = assert(io.open("modules/alts/settings/alts_providers.lua", "rb")):read("*a")
    assert(altsProvSrc:find("RefreshAltsEvents", 1, true),
           "alts_providers.lua must invoke Storage.RefreshAltsEvents when scanner checkboxes toggle")
end

print("OK: perf_05_storage_collector_test (all 8 suites passed)")
