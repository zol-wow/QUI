-- Installs the real ns.CombatQueue (cut out of core/utils.lua) on a stub ns.
--
--   local queue = dofile("tools/_combat_queue.lua")(ns[, opts])
--
-- opts.env          environment that holds InCombatLockdown/CreateFrame (default _G)
-- opts.createFrame  frame factory; false keeps the queue off the test's frames
--
-- Frames stay apart, as in the client:
--   queue.CombatEnd()      frame 0: PLAYER_REGEN_ENABLED, immediate tier only. With
--                          a frame factory, the test's own dispatch does the same.
--   queue.StepDeferred()   one later frame. False if the queue wanted no OnUpdate.
--   queue.FlushDeferred()  as many frames as it takes. Returns how many.
--   queue.Ticking()        whether the queue wants an OnUpdate.
local file = assert(io.open("core/utils.lua", "rb"))
local source = file:read("*a")
file:close()
local first = assert(source:find("do\n    local CombatQueue = {}", 1, true))
local last = assert(source:find("\nend\n", first, true))
local block = "local ns, Helpers = ...\n" .. source:sub(first, last + 4)

return function(ns, opts)
    opts = opts or {}
    local env = opts.env or _G
    local queue = { events = {} }
    local onEvent, onUpdate
    local clock = 0

    function queue.CombatEnd()
        if queue.events.PLAYER_REGEN_ENABLED then onEvent(nil, "PLAYER_REGEN_ENABLED") end
    end

    function queue.Ticking()
        return onUpdate ~= nil
    end

    function queue.StepDeferred()
        if not onUpdate then return false end
        onUpdate()
        return true
    end

    function queue.FlushDeferred()
        local frames = 0
        while queue.StepDeferred() do
            frames = frames + 1
            assert(frames < 1000, "combat queue never parked")
        end
        return frames
    end

    local function CreateFrame()
        local factory = opts.createFrame
        if factory == nil then factory = env.CreateFrame end
        local real = factory and factory("Frame") or {}
        local frame = {}
        function frame.RegisterEvent(_, event)
            queue.events[event] = true
            if real.RegisterEvent then real:RegisterEvent(event) end
        end
        function frame.UnregisterEvent(_, event)
            queue.events[event] = nil
            if real.UnregisterEvent then real:UnregisterEvent(event) end
        end
        function frame.SetScript(_, script, handler)
            if script == "OnUpdate" then
                onUpdate = handler
            else
                onEvent = handler
                if real.SetScript then
                    real:SetScript("OnEvent", function(_, event)
                        if event == nil or event == "PLAYER_REGEN_ENABLED" then queue.CombatEnd() end
                    end)
                end
            end
        end
        return frame
    end

    local sandbox = setmetatable({
        CreateFrame = CreateFrame,
        GetTime = function() clock = clock + 1; return clock end,
        debugprofilestop = function() return 0 end,
        -- Let a failing task fail the test unless the stub ns has a SafeCall.
        xpcall = function(fn) fn() end,
    }, { __index = env })
    local helpers = ns.Helpers and ns.Helpers.IsSecretValue and ns.Helpers
        or { IsSecretValue = function() return false end }
    setfenv(assert(loadstring(block, "=combat_queue")), sandbox)(ns, helpers)
    return queue
end
