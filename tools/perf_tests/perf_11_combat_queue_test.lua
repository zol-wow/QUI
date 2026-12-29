-- tools/perf_tests/perf_11_combat_queue_test.lua
-- Regression + performance test for optimization #11 (ns.CombatQueue):
--   1. The scheduler itself, loaded from the real core/utils.lua
--   2. Real migrated modules sharing one queue: nothing registered while idle,
--      and the deferred work still lands after combat
--   3. The window between combat end and the deferred tick: newer changes win,
--      protected work does not wait for it
--   4. Allocation in the steady state
--   5. Static count of PLAYER_REGEN_ENABLED registrations before and after
--
-- Run from the repo root with luajit, luajit -joff and Lua 5.1:
--   luajit tools/perf_tests/perf_11_combat_queue_test.lua

local REGEN = "PLAYER_REGEN_ENABLED"
local loadstring = loadstring or load -- luacheck: ignore 143

local passed, failures = 0, 0
local function check(name, ok, detail)
    if ok then
        passed = passed + 1
        print(("  ok  %s"):format(name))
    else
        failures = failures + 1
        print(("FAIL  %s  %s"):format(name, detail and tostring(detail) or ""))
    end
end

local function eq(name, got, want)
    check(name, got == want, ("got %s, want %s"):format(tostring(got), tostring(want)))
end

local function readFile(path)
    local fh = assert(io.open(path, "rb"), "failed to open " .. path)
    local text = fh:read("*a")
    fh:close()
    return text
end

---------------------------------------------------------------------------
-- A small client: frames, events, timers, a clock and combat lockdown
---------------------------------------------------------------------------
local FRAME_SECONDS = 1 / 60

local FrameMethods = {}
local frameMeta = { __index = FrameMethods }

-- Setters that only need to exist.
for name in ([[
    SetFrameStrata SetFrameLevel SetClampedToScreen EnableMouse SetPoint ClearAllPoints
    SetAllPoints RegisterForClicks SetJustifyH SetTextColor SetColorTexture SetTexture
    SetStatusBarColor SetStatusBarTexture SetFormattedText SetHeight SetWidth SetMovable
    SetScale SetDesaturated RegisterForDrag SetEnabled SetUnit SetClipsChildren SetWordWrap
    SetTexCoord SetOrientation SetFontObject SetChecked SetJustifyV
]]):gmatch("%S+") do
    FrameMethods[name] = function() end
end

function FrameMethods:RegisterEvent(event)
    self.world.registerCalls = self.world.registerCalls + 1
    local list = self.world.listeners[event]
    if not list then
        list = {}
        self.world.listeners[event] = list
    end
    for i = 1, #list do if list[i] == self then return end end
    list[#list + 1] = self
end
FrameMethods.RegisterUnitEvent = FrameMethods.RegisterEvent

function FrameMethods:UnregisterEvent(event)
    local list = self.world.listeners[event]
    for i = 1, list and #list or 0 do
        if list[i] == self then
            table.remove(list, i)
            return
        end
    end
end

function FrameMethods:IsEventRegistered(event)
    for _, frame in ipairs(self.world.listeners[event] or {}) do
        if frame == self then return true end
    end
    return false
end

function FrameMethods:UnregisterAllEvents()
    for event in pairs(self.world.listeners) do self:UnregisterEvent(event) end
end

function FrameMethods:SetScript(which, fn)
    if which == "OnUpdate" then
        self.onUpdate = fn or false
    else
        self.scripts[which] = fn
    end
end
function FrameMethods:GetScript(which)
    if which == "OnUpdate" then return self.onUpdate or nil end
    return self.scripts[which]
end
function FrameMethods:HookScript(which, fn)
    local list = self.hooks[which]
    if not list then
        list = {}
        self.hooks[which] = list
    end
    list[#list + 1] = fn
end
-- Runs the script's hooks. Show, Hide and the like do not run them by themselves, events do.
function FrameMethods:Run(which, ...)
    for _, fn in ipairs(self.hooks[which]) do fn(self, ...) end
end
function FrameMethods:SetParent(parent) self.parent = parent end
function FrameMethods:GetParent() return self.parent end
function FrameMethods:Show() self.shown = true end
function FrameMethods:Hide() self.shown = false end
function FrameMethods:IsShown() return self.shown end
function FrameMethods:SetShown(shown) self.shown = shown and true or false end
function FrameMethods:SetAlpha(alpha) self.alpha = alpha end
function FrameMethods:SetSize(w, h) self.width, self.height = w, h end
function FrameMethods:GetWidth() return self.width end
function FrameMethods:GetHeight() return self.height end
function FrameMethods:SetText(text) self.text = text end
function FrameMethods:SetValue(value) self.value = value end
function FrameMethods:SetMinMaxValues(low, high) self.low, self.high = low, high end
function FrameMethods:SetAttribute(name, value)
    assert(not self.world.combat, "protected SetAttribute during combat")
    self.attributes[name] = value
end
function FrameMethods:CreateTexture() return self.world:NewFrame("Texture") end
function FrameMethods:CreateFontString() return self.world:NewFrame("FontString") end

local World = {}
World.__index = World

local SECRET = newproxy and newproxy() or function() end

function World:NewFrame(kind, name)
    local frame = setmetatable({
        world = self, kind = kind or "Frame", name = name,
        shown = true, alpha = 1, width = 100, height = 20,
        scripts = {}, hooks = {}, attributes = {}, onUpdate = false,
    }, frameMeta)
    self.frames[#self.frames + 1] = frame
    if name then self.env[name] = frame end
    return frame
end

local function NewWorld(opts)
    opts = opts or {}
    local world = setmetatable({
        combat = false, time = 100, clock = 0,
        frames = {}, listeners = {}, timers = {}, errors = {},
        registerCalls = 0,
    }, World)
    local env = setmetatable({}, { __index = _G })
    world.env = env
    env._G = env
    env.CreateFrame = function(kind, name) return world:NewFrame(kind, name) end
    env.InCombatLockdown = function() return world.combat end
    env.GetTime = function() return world.time end
    if opts.noProfileClock then
        env.debugprofilestop = false
    else
        env.debugprofilestop = function() return world.clock end
    end
    env.issecretvalue = function(value) return rawequal(value, SECRET) end
    env.geterrorhandler = function()
        return function(err) world.errors[#world.errors + 1] = tostring(err) end
    end
    env.C_Timer = {
        After = function(delay, fn)
            world.timers[#world.timers + 1] = { at = world.time + delay, fn = fn }
        end,
        NewTimer = function(delay, fn)
            local timer = { at = world.time + delay, fn = fn }
            function timer.Cancel() timer.fn = nil end
            world.timers[#world.timers + 1] = timer
            return timer
        end,
    }
    env.hooksecurefunc = function(owner, method, hook)
        if type(owner) == "string" then owner, method, hook = env, owner, method end
        local original = owner[method]
        assert(type(original) == "function", "hooksecurefunc: no function " .. tostring(method))
        owner[method] = function(...)
            original(...)
            hook(...)
        end
    end
    env.wipe = function(t)
        for k in pairs(t) do t[k] = nil end
        return t
    end
    env.strtrim = function(s) return (s:gsub("^%s+", ""):gsub("%s+$", "")) end
    env.GetLocale = function() return "enUS" end
    env.LibStub = function() end
    env.UIParent = world:NewFrame("Frame")

    world.ns = {
        L = setmetatable({}, { __index = function(_, key) return key end }),
        Addon = {},
    }
    if opts.sentinel then
        env.issecretvalue = _G.issecretvalue
        world.loadfile = opts.sentinel.LoadInstrumented
    end
    if opts.debugRegister then world.ns.DebugRegister = opts.debugRegister end
    world:Load("core/utils.lua")
    if not opts.noSafeCall then world:Load("core/safecall.lua") end
    return world, world.ns.CombatQueue
end

function World:Load(path, env)
    local chunk
    if self.loadfile then
        chunk = assert(self.loadfile(path))
    else
        chunk = assert(loadstring(readFile(path), "@" .. path))
    end
    return setfenv(chunk, env or self.env)("QUI", self.ns)
end

function World:Registered(event)
    local list = self.listeners[event or REGEN]
    return list and #list or 0
end

-- Frames burning an OnUpdate tick.
function World:Ticking()
    local n = 0
    for i = 1, #self.frames do
        if self.frames[i].onUpdate then n = n + 1 end
    end
    return n
end

function World:Fire(event, ...)
    local list = self.listeners[event]
    if not list then return end
    local snapshot = {}
    for i = 1, #list do snapshot[i] = list[i] end
    for i = 1, #snapshot do
        local frame, stillThere = snapshot[i], false
        for j = 1, #list do stillThere = stillThere or list[j] == frame end
        if stillThere then
            frame.scripts.OnEvent(frame, event, ...)
            if frame.hooks.OnEvent then frame:Run("OnEvent", event, ...) end
        end
    end
end

-- One rendered frame: timers, then `during` (event dispatch), then OnUpdate, all
-- at the same GetTime(), as in the client.
function World:Frame(during)
    self.time = self.time + FRAME_SECONDS
    local due = self.timers
    self.timers = {}
    for _, timer in ipairs(due) do
        if timer.at > self.time then
            self.timers[#self.timers + 1] = timer
        elseif timer.fn then
            timer.fn()
        end
    end
    if during then during() end
    for i = 1, #self.frames do
        local frame = self.frames[i]
        if frame.onUpdate and frame.shown then frame.onUpdate(frame, FRAME_SECONDS) end
    end
end

function World:Frames(n)
    for _ = 1, n do self:Frame() end
end

function World:EnterCombat()
    self:Frame(function()
        self:Fire("PLAYER_REGEN_DISABLED")
        self.combat = true
    end)
end

function World:LeaveCombat()
    self:Frame(function()
        self.combat = false
        self:Fire(REGEN)
    end)
end

-- A task that appends `label` to `log` and costs `ms` on the profiling clock.
local function Recorder(world, log)
    return function(label, ms, extra)
        return function()
            log[#log + 1] = label
            world.clock = world.clock + (ms or 0)
            if extra then extra() end
        end
    end
end

local function Joined(log) return table.concat(log, " ") end

-- A file-local of a loaded module, found through the functions that use it.
local function Local(fn, name)
    local seen, fns = { [fn] = true }, { fn }
    local i = 1
    while fns[i] do
        local n = 1
        local key, value = debug.getupvalue(fns[i], n)
        while key do
            if key == name then return value end
            if type(value) == "function" and not seen[value] then
                seen[value] = true
                fns[#fns + 1] = value
            end
            n = n + 1
            key, value = debug.getupvalue(fns[i], n)
        end
        i = i + 1
    end
    error("no local named " .. name)
end

---------------------------------------------------------------------------
print("\n1. Idle cost and registration")
---------------------------------------------------------------------------
do
    local world, queue = NewWorld()
    local framesAtLoad = #world.frames
    eq("loading core/utils.lua registers no PLAYER_REGEN_ENABLED", world:Registered(), 0)
    eq("loading core/utils.lua starts no OnUpdate", world:Ticking(), 0)
    check("nothing is pending at load", not queue.HasPending())

    local ran = 0
    eq("RunOrQueue out of combat runs at once", queue.RunOrQueue("a", function() ran = ran + 1 end), true)
    eq("RunOrQueue ran the task", ran, 1)
    eq("RunOrQueue out of combat creates no frame", #world.frames, framesAtLoad)
    eq("RunOrQueue out of combat registers nothing", world:Registered(), 0)

    world:EnterCombat()
    eq("combat alone registers nothing", world:Registered(), 0)
    eq("RunOrQueue in combat queues", queue.RunOrQueue("a", function() ran = ran + 1 end, "immediate"), false)
    eq("RunOrQueue did not run in combat", ran, 1)
    check("IsPending sees the queued key", queue.IsPending("a"))
    check("HasPending sees the queued key", queue.HasPending())
    eq("first enqueue registers the event once", world:Registered(), 1)
    local calls = world.registerCalls
    queue.Enqueue("b", function() end)
    queue.Enqueue("c", function() end, "immediate")
    eq("later enqueues do not register again", world.registerCalls, calls)
    eq("one frame serves every task", #world.frames, framesAtLoad + 1)
    eq("waiting in combat needs no OnUpdate", world:Ticking(), 0)

    world:LeaveCombat()
    eq("queued RunOrQueue task ran on combat end", ran, 2)
    eq("event stays registered while deferred work is left", world:Registered(), 1)
    world:Frame()
    eq("event is unregistered once drained", world:Registered(), 0)
    eq("OnUpdate parks once drained", world:Ticking(), 0)
    check("nothing pending once drained", not queue.HasPending() and not queue.IsPending("b"))

    world:EnterCombat()
    queue.Enqueue("a", function() ran = ran + 1 end, "immediate")
    eq("new work registers the event again", world:Registered(), 1)
    world:LeaveCombat()
    eq("immediate-only drain unregisters on the event itself", world:Registered(), 0)
    eq("immediate-only drain leaves no OnUpdate", world:Ticking(), 0)
    eq("re-queued key ran again", ran, 3)
    eq("no errors were reported", #world.errors, 0)
end

---------------------------------------------------------------------------
print("\n2. Coalescing, promotion and Cancel")
---------------------------------------------------------------------------
do
    local world, queue = NewWorld()
    local log = {}
    local task = Recorder(world, log)

    world:EnterCombat()
    queue.Enqueue("x", task("old"), "immediate")
    queue.Enqueue("y", task("y"), "immediate")
    queue.Enqueue("x", task("new"), "immediate")
    world:LeaveCombat()
    eq("same key keeps its place and runs only the latest callback", Joined(log), "new y")

    log = {}
    task = Recorder(world, log)
    world:EnterCombat()
    queue.Enqueue("p", task("p"), "deferred")
    queue.Enqueue("q", task("q"), "deferred")
    queue.Enqueue("i", task("i"), "immediate")
    queue.Enqueue("p", task("promoted"), "immediate")
    world:LeaveCombat()
    eq("promoted entry runs on frame 0, after earlier immediates", Joined(log), "i promoted")
    world:Frame()
    eq("promoted entry does not run a second time", Joined(log), "i promoted q")

    log = {}
    task = Recorder(world, log)
    world:EnterCombat()
    queue.Enqueue("i", task("first"), "immediate")
    queue.Enqueue("i", task("second"), "deferred")
    world:LeaveCombat()
    eq("a deferred re-enqueue never demotes an immediate entry", Joined(log), "second")

    for _, tier in ipairs({ "immediate", "deferred" }) do
        for _, victim in ipairs({ "a", "b", "c" }) do
            log = {}
            task = Recorder(world, log)
            world:EnterCombat()
            for _, key in ipairs({ "a", "b", "c" }) do queue.Enqueue(key, task(key), tier) end
            local cancelled = queue.Cancel(victim)
            world:LeaveCombat()
            world:Frame()
            eq(("Cancel(%s) from the %s tier keeps the others in order"):format(victim, tier),
                tostring(cancelled) .. " " .. Joined(log),
                "true " .. (("a b c"):gsub(victim, ""):gsub("^%s+", ""):gsub("%s+$", ""):gsub("%s+", " ")))
        end
    end

    world:EnterCombat()
    queue.Enqueue("only", task("only"))
    queue.Cancel("only")
    check("cancelling the last entry empties the queue", not queue.HasPending())
    eq("cancelling the last entry unregisters the event", world:Registered(), 0)
    eq("Cancel of an unknown key", queue.Cancel("nope"), false)
    eq("Cancel of an already finished key", queue.Cancel("a"), false)
    eq("Cancel(nil)", queue.Cancel(nil), false)
    world:LeaveCombat()

    log = {}
    task = Recorder(world, log)
    world:EnterCombat()
    queue.Enqueue("r", task("stale"))
    world.combat = false -- lockdown lifts before the event is dispatched
    queue.RunOrQueue("r", task("now"))
    world:LeaveCombat()
    world:Frames(2)
    eq("RunOrQueue running now drops the queued task with that key", Joined(log), "now")
end

---------------------------------------------------------------------------
print("\n3. Order and tiers")
---------------------------------------------------------------------------
do
    local world, queue = NewWorld()
    local log = {}
    local task = Recorder(world, log)
    world:EnterCombat()
    local wantImmediate, wantAll = {}, {}
    for i = 1, 40 do
        local tier = i % 3 == 0 and "deferred" or "immediate"
        queue.Enqueue("k" .. i, task("k" .. i), tier)
        if tier == "immediate" then wantImmediate[#wantImmediate + 1] = "k" .. i end
    end
    for _, label in ipairs(wantImmediate) do wantAll[#wantAll + 1] = label end
    for i = 3, 40, 3 do wantAll[#wantAll + 1] = "k" .. i end
    world:Frames(5)
    eq("nothing runs while combat lasts", #log, 0)
    -- LeaveCombat also runs OnUpdate at the event's own GetTime().
    world:LeaveCombat()
    eq("frame 0 runs every immediate task in FIFO order and nothing else", Joined(log), Joined(wantImmediate))
    world:Frame()
    eq("deferred tasks follow in FIFO order on frame 1", Joined(log), Joined(wantAll))
    eq("queue is drained", world:Registered() + world:Ticking(), 0)

    log = {}
    task = Recorder(world, log)
    queue.Enqueue("ooc", task("default"))
    eq("work queued out of combat does not run inline", #log, 0)
    world:Frame()
    eq("work queued out of combat runs on the next frame", Joined(log), "default")
    eq("and parks again", world:Registered() + world:Ticking(), 0)

    -- afterNextCombat: wait for the next combat end, at no idle cost.
    log = {}
    task = Recorder(world, log)
    queue.Enqueue("held", task("held"), "immediate", true)
    queue.Enqueue("heldLate", task("heldLate"), "deferred", true)
    world:Frames(10)
    eq("held work ignores ordinary frames", #log, 0)
    check("held work counts as pending", queue.IsPending("held") and queue.HasPending())
    eq("held work listens for combat end", world:Registered(), 1)
    eq("held work does not tick", world:Ticking(), 0)
    world:EnterCombat()
    queue.Enqueue("later", task("later"), "immediate")
    world:LeaveCombat()
    eq("held immediate work runs on frame 0", Joined(log), "later held")
    world:Frame()
    eq("held deferred work runs on frame 1", Joined(log), "later held heldLate")
    eq("held work drained", world:Registered() + world:Ticking(), 0)

    log = {}
    task = Recorder(world, log)
    queue.Enqueue("held", task("held"), "deferred", true)
    queue.Enqueue("held", task("released"), "deferred")
    world:Frame()
    eq("re-enqueue without afterNextCombat releases held work", Joined(log), "released")
end

---------------------------------------------------------------------------
print("\n4. Deferred frame budget")
---------------------------------------------------------------------------
do
    local function PerFrame(cost, n, opts)
        local world, queue = NewWorld(opts)
        local log = {}
        local task = Recorder(world, log)
        world:EnterCombat()
        for i = 1, n do queue.Enqueue(i, task(i, cost)) end
        world:LeaveCombat()
        local counts, before, frames = {}, #log, 0
        while queue.HasPending() and frames < 100 do
            world:Frame()
            counts[#counts + 1] = #log - before
            before = #log
            frames = frames + 1
        end
        return Joined(counts), Joined(log), world
    end

    local counts, order, world = PerFrame(0.5, 10)
    eq("0.5 ms tasks: four fit in 2 ms", counts, "4 4 2")
    eq("staggering keeps FIFO order", order, "1 2 3 4 5 6 7 8 9 10")
    eq("staggered drain parks", world:Registered() + world:Ticking(), 0)
    eq("tasks over budget run one per frame", (PerFrame(5, 4)), "1 1 1 1")
    eq("a task that lands just under budget lets one more in", (PerFrame(1.9, 4)), "2 2")
    eq("free tasks all run in one frame", (PerFrame(0, 25)), "25")
    eq("no profiling clock: one task per frame", (PerFrame(0, 3, { noProfileClock = true })), "1 1 1")
    eq("a task that restarts the clock ends the frame", (PerFrame(-1, 3)), "1 1 1")

    -- Immediate work left over from a pause counts toward the frame it resumes in.
    local w, queue = NewWorld()
    local log = {}
    local task = Recorder(w, log)
    queue.Enqueue("i", task("i", 3), "immediate")
    queue.Enqueue("d", task("d"), "deferred")
    w:Frame()
    eq("a spent frame starts no deferred task", Joined(log), "i")
    w:Frame()
    eq("which runs on the next one", Joined(log), "i d")
end

---------------------------------------------------------------------------
print("\n5. Combat re-entry")
---------------------------------------------------------------------------
do
    local world, queue = NewWorld()
    local log = {}
    local task = Recorder(world, log)
    local function Reenter() world.combat = true end

    world:EnterCombat()
    queue.Enqueue("i1", task("i1"), "immediate")
    queue.Enqueue("i2", task("i2", 0, Reenter), "immediate")
    queue.Enqueue("i3", task("i3"), "immediate")
    queue.Enqueue("d1", task("d1"))
    queue.Enqueue("i4", task("i4"), "immediate")
    world:LeaveCombat()
    eq("mid-immediate: stops right after combat resumes", Joined(log), "i1 i2")
    eq("mid-immediate: stays registered", world:Registered(), 1)
    eq("mid-immediate: OnUpdate is parked", world:Ticking(), 0)
    world:Frames(5)
    eq("mid-immediate: nothing runs in combat", Joined(log), "i1 i2")
    check("mid-immediate: the rest is still pending",
        queue.IsPending("i3") and queue.IsPending("i4") and queue.IsPending("d1"))
    queue.Enqueue("i5", task("i5"), "immediate")
    world:LeaveCombat()
    eq("mid-immediate: resumes in order on the next combat end", Joined(log), "i1 i2 i3 i4 i5")
    world:Frame()
    eq("mid-immediate: deferred follows", Joined(log), "i1 i2 i3 i4 i5 d1")
    eq("mid-immediate: drained", world:Registered() + world:Ticking(), 0)

    log = {}
    task = Recorder(world, log)
    world:EnterCombat()
    queue.Enqueue("d1", task("d1"))
    queue.Enqueue("d2", task("d2", 0, Reenter))
    queue.Enqueue("d3", task("d3"))
    queue.Enqueue("d4", task("d4", 3))
    queue.Enqueue("d5", task("d5"))
    world:LeaveCombat()
    world:Frame()
    eq("mid-deferred: stops inside the frame", Joined(log), "d1 d2")
    eq("mid-deferred: stays registered", world:Registered(), 1)
    eq("mid-deferred: OnUpdate is parked", world:Ticking(), 0)
    world:Frames(5)
    eq("mid-deferred: nothing runs in combat", Joined(log), "d1 d2")
    world:LeaveCombat()
    eq("mid-deferred: frame 0 of the next combat end stays free", Joined(log), "d1 d2")
    world:Frame()
    eq("mid-deferred: resumes in order", Joined(log), "d1 d2 d3 d4")

    -- Combat starts between two budgeted frames, before the OnUpdate runs.
    world:EnterCombat()
    eq("between frames: the tick after lockdown runs nothing", Joined(log), "d1 d2 d3 d4")
    eq("between frames: and parks", world:Ticking(), 0)
    eq("between frames: but stays registered", world:Registered(), 1)
    world:LeaveCombat()
    world:Frame()
    eq("between frames: the last task lands", Joined(log), "d1 d2 d3 d4 d5")
    eq("between frames: drained", world:Registered() + world:Ticking(), 0)

    -- Queued out of combat, but combat starts before the next frame.
    log = {}
    task = Recorder(world, log)
    queue.Enqueue("ooc", task("ooc"))
    world:EnterCombat()
    eq("out-of-combat work caught by combat waits", #log, 0)
    world:LeaveCombat()
    world:Frame()
    eq("and runs after it", Joined(log), "ooc")
end

---------------------------------------------------------------------------
print("\n6. Errors")
---------------------------------------------------------------------------
for _, variant in ipairs({ { label = "ns.SafeCall" }, { label = "before core/safecall.lua", noSafeCall = true } }) do
    local world, queue = NewWorld(variant)
    local log = {}
    local task = Recorder(world, log)
    local function Boom(label) return function() log[#log + 1] = label; error("boom " .. label) end end
    world:EnterCombat()
    queue.Enqueue("i1", Boom("i1"), "immediate")
    queue.Enqueue("i2", task("i2"), "immediate")
    queue.Enqueue("d1", Boom("d1"))
    queue.Enqueue("d2", task("d2"))
    local ok, err = pcall(function()
        world:LeaveCombat()
        world:Frames(2)
    end)
    check(variant.label .. ": errors do not escape the queue", ok, err)
    eq(variant.label .. ": later tasks still run", Joined(log), "i1 i2 d1 d2")
    check(variant.label .. ": both errors reach the error handler",
        #world.errors == 2 and world.errors[1]:find("boom i1", 1, true) and world.errors[2]:find("boom d1", 1, true),
        table.concat(world.errors, " | "))
    eq(variant.label .. ": the queue still drains", world:Registered() + world:Ticking(), 0)
    world:EnterCombat()
    queue.Enqueue("i1", task("again"), "immediate")
    world:LeaveCombat()
    eq(variant.label .. ": a key that failed can be used again", log[#log], "again")
end

---------------------------------------------------------------------------
print("\n7. Re-entrancy")
---------------------------------------------------------------------------
do
    local world, queue = NewWorld()
    local log = {}
    local task = Recorder(world, log)

    local selfPending
    local function Requeue()
        log[#log + 1] = "again"
        selfPending = queue.IsPending("self")
        queue.Enqueue("self", Requeue, "immediate")
    end
    world:EnterCombat()
    queue.Enqueue("self", Requeue, "immediate")
    world:LeaveCombat()
    eq("a task that queues itself runs once per frame", Joined(log), "again")
    eq("a running task is no longer pending", selfPending, false)
    world:Frame()
    eq("and runs again on the next frame", Joined(log), "again again")
    queue.Cancel("self")
    eq("until cancelled", world:Registered() + world:Ticking(), 0)

    log = {}
    task = Recorder(world, log)
    world:EnterCombat()
    queue.Enqueue("a", task("a", 0, function()
        queue.Cancel("b")
        queue.Enqueue("new", task("new"), "immediate")
        queue.Enqueue("d", task("d-updated"))
        queue.Enqueue("c", task("c-updated"), "immediate")
    end), "immediate")
    queue.Enqueue("b", task("b"), "immediate")
    queue.Enqueue("c", task("c"), "immediate")
    queue.Enqueue("d", task("d"))
    world:LeaveCombat()
    eq("a task can cancel and update tasks behind it", Joined(log), "a c-updated")
    world:Frame()
    eq("work added mid-drain runs next frame, immediates first", Joined(log), "a c-updated new d-updated")
    eq("nothing is left over", world:Registered() + world:Ticking(), 0)

    log = {}
    task = Recorder(world, log)
    world:EnterCombat()
    queue.Enqueue("a", task("a", 0, function()
        queue.Cancel("b")
        queue.Enqueue("tail", task("tail"))
        queue.Enqueue("urgent", task("urgent"), "immediate")
    end))
    queue.Enqueue("b", task("b"))
    queue.Enqueue("c", task("c"))
    world:LeaveCombat()
    world:Frame()
    eq("the same holds inside a deferred drain", Joined(log), "a c")
    world:Frame()
    eq("and new immediates overtake new deferred work", Joined(log), "a c urgent tail")

    log = {}
    task = Recorder(world, log)
    world:EnterCombat()
    queue.Enqueue("last", task("last", 0, function() queue.Cancel("last") end), "immediate")
    queue.Enqueue("nested", task("nested", 0, function()
        world:Fire(REGEN)
        log[#log + 1] = "returned"
    end), "immediate")
    queue.Enqueue("after", task("after"), "immediate")
    world:LeaveCombat()
    eq("a nested combat-end dispatch does not start a second drain", Joined(log), "last nested returned after")
    eq("and leaves nothing behind", world:Registered() + world:Ticking(), 0)

    log = {}
    task = Recorder(world, log)
    world:EnterCombat()
    queue.Enqueue("outer", task("outer", 0, function()
        queue.RunOrQueue("inner", task("inner"), "immediate")
    end), "immediate")
    queue.Enqueue("inner", task("stale"), "immediate")
    world:LeaveCombat()
    eq("RunOrQueue inside a task replaces the queued copy", Joined(log), "outer inner")

    -- A held retry must not spin within the combat end that runs it.
    local tries = 0
    local function Retry()
        tries = tries + 1
        queue.Enqueue("retry", Retry, "immediate", true)
    end
    queue.Enqueue("retry", Retry, "immediate", true)
    for want = 1, 3 do
        world:EnterCombat()
        world:LeaveCombat()
        world:Frames(3)
        eq("a held retry runs once per combat end, try " .. want, tries, want)
    end
    queue.Cancel("retry")
end

---------------------------------------------------------------------------
print("\n8. Keys and arguments")
---------------------------------------------------------------------------
do
    local world, queue = NewWorld()
    local log = {}
    local task = Recorder(world, log)
    world:EnterCombat()
    eq("Enqueue rejects a missing callback", queue.Enqueue("x", nil), false)
    eq("RunOrQueue rejects a missing callback", queue.RunOrQueue("x", nil), false)
    check("a rejected call queues nothing", not queue.HasPending() and world:Registered() == 0)

    local a, b = task("a"), task("b")
    queue.Enqueue(nil, a)
    queue.Enqueue(nil, b)
    queue.Enqueue(nil, a)
    check("without a key the callback is the key", queue.IsPending(a) and queue.IsPending(b))
    local fromSecret = task("secret")
    local ok = pcall(queue.Enqueue, SECRET, fromSecret)
    check("a secret key falls back to the callback", ok and queue.IsPending(fromSecret))
    eq("IsPending of a secret key", queue.IsPending(SECRET), false)
    eq("Cancel of a secret key", queue.Cancel(SECRET), false)
    local frameKey = world:NewFrame()
    queue.Enqueue(frameKey, task("frame"))
    frameKey = nil -- luacheck: ignore 311
    collectgarbage("collect")
    collectgarbage("collect")
    world:LeaveCombat()
    world:Frame()
    eq("pending work survives garbage collection", Joined(log), "a b secret frame")

    local registered
    local dbgWorld = NewWorld({ debugRegister = function(fn) registered = fn end })
    registered()
    local entry = dbgWorld.ns.QUI_PerfRegistry[1]
    check("the profiler entry names the queue frame", entry.name == "CombatQueue" and entry.frame ~= nil)
    eq("exposing it to the profiler registers no event", dbgWorld:Registered(), 0)
end

---------------------------------------------------------------------------
print("\n9. Migrated modules")
---------------------------------------------------------------------------
do
    local world, queue = NewWorld()
    local env, ns = world.env, world.ns

    -- What the modules below need from the client and from QUI.
    local profile = {
        general = {
            focusMarker = { enabled = true, marker = 3, writeMacro = false },
            healerMana = { enabled = true, instanceOnly = false },
        },
        quiGroupFrames = { enabled = true, friendlyBosses = { enabled = true } },
    }
    ns.Addon.db = { profile = profile }
    ns.Helpers.GetCore = function() return ns.Addon end
    ns.Helpers.ApplyBarStyle = function() end
    ns.Helpers.CreateDBGetter = function(key) return function() return profile[key] end end

    local cvars = {}
    env.SetCVar = function(name, value)
        assert(not world.combat, "SetCVar during combat")
        cvars[name] = value
    end
    ns.QUI_Nameplates = {}

    local drivers = 0
    env.RegisterStateDriver = function()
        assert(not world.combat, "RegisterStateDriver during combat")
        drivers = drivers + 1
    end
    env.UnregisterStateDriver = function() drivers = drivers - 1 end
    ns.QUI_GroupFrameChrome = {
        FRIENDLY_BOSS_COUNT = 5,
        CreateFriendlyBossBar = function() return world:NewFrame("StatusBar") end,
        LayoutFriendlyBosses = function() end,
    }
    env.GameTooltip_Hide = function() end

    local healerRole = "HEALER"
    env.IsInGroup = function() return true end
    env.IsInRaid = function() return false end
    env.IsInInstance = function() return true end
    env.UnitExists = function(unit) return unit == "player" or unit == "party1" end
    env.UnitGroupRolesAssigned = function(unit) return unit == "party1" and healerRole or "DAMAGER" end
    env.UnitName = function(unit) return unit end
    env.UnitClass = function() return "Priest", "PRIEST" end
    env.UnitPower = function() return 50 end
    env.UnitPowerMax = function() return 100 end

    local viewerEnabled, popups = false, 0
    env.C_CVar = {
        AreCVarsLoaded = function() return true end,
        GetCVarBool = function() return viewerEnabled end,
    }
    env.StaticPopupDialogs = {}
    env.StaticPopup_Show = function()
        assert(not world.combat, "popup during combat")
        popups = popups + 1
    end
    env.StaticPopup_Hide = function() end

    local positioned = 0
    ns.QUI_TestIntegration = { ApplyAllPositions = function() positioned = positioned + 1 end }

    local modules = {
        "core/backdrop_deferred.lua",
        "core/aura_glue.lua",
        "QUI_Nameplates/nameplates/cvars.lua",
        "QUI_CDM/cdm/cdm_editmode_policy.lua",
        "QUI_CDM/cdm/cdm_talent_conditions.lua",
        "QUI_GroupFrames/groupframes/groupframes_friendly_bosses.lua",
        "modules/integrations/integration_shared.lua",
        "modules/qol/focus_marker.lua",
        "modules/qol/healer_mana.lua",
    }
    for _, path in ipairs(modules) do
        local before = world:Registered()
        world:Load(path)
        eq(path .. " registers nothing at load", world:Registered() - before, 0)
    end
    world:Frame(function() world:Fire("PLAYER_ENTERING_WORLD") end)
    world:Frames(3)
    eq("a full login leaves no combat-end listener", world:Registered(), 0)
    eq("a full login leaves no OnUpdate", world:Ticking(), 0)
    eq("the edit mode notice showed at login", popups, 1)

    world:EnterCombat()
    world:Frame()
    eq("entering combat leaves no combat-end listener", world:Registered(), 0)

    -- Everything below asks for work the client forbids during combat.
    local hidden = world:NewFrame()
    ns.Helpers.DeferredHideOnShow(hidden, { combatCheck = false, clearAlpha = true })
    hidden:Show()
    world:Frame() -- its zero-second timer

    local backdropCalls = {}
    local plate = world:NewFrame()
    function plate:SetBackdrop(info)
        assert(not world.combat, "SetBackdrop during combat")
        backdropCalls[#backdropCalls + 1] = info
    end
    function plate:SetBackdropColor(r) self.bg = r end
    function plate:SetBackdropBorderColor(r) self.border = r end
    local info = {}
    ns.Addon.SafeSetBackdrop(plate, info, { 1, 0, 0 }, { 0.25, 0, 0 })
    eq("backdrops: nothing is set in combat", #backdropCalls, 0)

    local tinted = world:NewFrame()
    function tinted:SetBackdropColor(r)
        assert(not world.combat, "SetBackdropColor during combat")
        self.bg = r
    end
    ns.Helpers.SetFrameBackdropColor(tinted, 0.5, 0, 0, 1)
    world.errors = {}

    local owner, auraWork = {}, 0
    ns.AuraGlue.QueueRegenWork(owner, function(o)
        assert(o == owner)
        auraWork = auraWork + 1
    end)
    ns.QUI_NameplatesCVars.Set("nameplateMaxScale", 1)
    ns.QUI_NameplatesCVars.Set("nameplateMaxScale", 2)
    ns.CDMTalentConditions.GetStates()
    ns.QUI_GroupFrameFriendlyBosses:Configure()
    ns.QUI_GroupFrameFriendlyBosses:Configure()
    ns.RefreshFocusMarker()
    profile.general.focusMarker.marker = 5
    ns.RefreshFocusMarker()
    healerRole = "TANK"
    ns.RefreshHealerMana()
    viewerEnabled = true
    world:Fire("CVAR_UPDATE", "cooldownViewerEnabled")
    ns.QUI_IntegrationShared.MakeCombatRetry("QUI_TestIntegration")()

    eq("eleven busy owners share one listener", world:Registered(), 1)
    world:Frames(3)
    eq("nothing ticks while combat lasts", world:Ticking(), 0)
    for _, key in ipairs({ "Helpers.CombatHide", "QUICore.Backdrops", "Helpers.BackdropColors", "AuraGlue.Flush",
        "Nameplates.CVars", "CDM.TalentConditions", "GroupFrames.FriendlyBosses", "FocusMarker",
        "HealerMana.Roster", "CDM.EditModePolicy", "QUI_TestIntegration" }) do
        check(key .. " is pending", queue.IsPending(key))
    end
    check("CombatHide: still shown in combat", hidden.shown)
    eq("CVars: not written in combat", cvars.nameplateMaxScale, nil)
    eq("friendly bosses: no secure drivers in combat", drivers, 0)
    eq("focus marker: no button in combat", env.QUI_FocusMarkerButton, nil)

    world:LeaveCombat()
    check("frame 0: CombatHide hid the frame", not hidden.shown and hidden.alpha == 0)
    eq("frame 0: aura work ran once", auraWork, 1)
    eq("frame 0: the latest CVar value was written", cvars.nameplateMaxScale, 2)
    eq("frame 0: friendly boss drivers are registered once each", drivers, 5)
    eq("frame 0: focus marker uses the latest setting",
        env.QUI_FocusMarkerButton and env.QUI_FocusMarkerButton.attributes.macrotext:match("(%d)$"), "5")
    check("frame 0: talent conditions were invalidated", not queue.IsPending("CDM.TalentConditions"))
    eq("frame 0: cosmetic work has not run yet", #backdropCalls, 0)
    check("frame 0: and is still queued", queue.IsPending("QUICore.Backdrops") and queue.IsPending("HealerMana.Roster"))
    eq("frame 0: the integration waits for its own delay", positioned, 0)

    world:Frames(2)
    eq("frame 1+: the backdrop is applied once", #backdropCalls, 1)
    check("frame 1+: with its colors", backdropCalls[1] == info and plate.border == 1 and plate.bg == 0.25)
    eq("frame 1+: the refused tint is restored", tinted.bg, 0.5)
    check("frame 1+: the healer bar went away with the healer", not env.QUI_HealerManaFrame.shown)
    eq("a fixed Cooldown Manager raises no second notice", popups, 1)
    eq("no module threw", table.concat(world.errors, " | "), "")
    eq("all modules idle: no combat-end listener", world:Registered(), 0)
    eq("all modules idle: no OnUpdate", world:Ticking(), 0)
    world:Frames(8)
    eq("the integration repositions 0.1 s after combat", positioned, 1)

    -- A second, quiet fight costs nothing at all.
    local calls = world.registerCalls
    world:EnterCombat()
    world:Frames(5)
    world:LeaveCombat()
    world:Frames(5)
    eq("a fight without deferred work registers nothing", world.registerCalls, calls)
    eq("and repeats no work", auraWork + #backdropCalls + positioned, 3)

    -- Disabling mid-fight withdraws the queued work.
    world:EnterCombat()
    ns.RefreshFocusMarker()
    profile.general.focusMarker.enabled = false
    ns.RefreshFocusMarker()
    check("disabling the focus marker cancels its task", not queue.HasPending())
    eq("and drops the listener", world:Registered(), 0)
    world:LeaveCombat()
end

---------------------------------------------------------------------------
print("\n10. Secret keys")
---------------------------------------------------------------------------
do
    -- core/utils.lua instrumented, so that comparing, testing or indexing with a
    -- secret throws as it does in the client.
    local Sentinel = dofile("tests/helpers/secret_sentinel.lua")
    local restore = Sentinel.InstallSecretStub()
    local secret = Sentinel.MakeSecretSentinel()
    local world, queue = NewWorld({ sentinel = Sentinel })
    local log = {}
    local task = Recorder(world, log)
    local function Safe(name, method, want, ...)
        local ok, got = pcall(queue[method], ...)
        check(name, ok and got == want, got)
    end

    local work = task("work")
    Safe("RunOrQueue(secret) runs at once out of combat", "RunOrQueue", true, secret, work)
    eq("and ran", Joined(log), "work")
    world:EnterCombat()
    Safe("RunOrQueue(secret) queues in combat", "RunOrQueue", false, secret, work)
    check("the callback stands in for the key", queue.IsPending(work))
    Safe("IsPending(secret)", "IsPending", false, secret)
    Safe("Cancel(secret)", "Cancel", false, secret)
    check("a secret matches no queued task", queue.IsPending(work))
    Safe("Enqueue(secret) replaces the same callback", "Enqueue", true, secret, work, "deferred", true)
    world.combat = false
    Safe("RunOrQueue(secret) before the event is dispatched", "RunOrQueue", true, secret, work)
    check("drops the queued copy, as Enqueue filed it", not queue.IsPending(work))
    world:LeaveCombat()
    world:Frames(2)
    eq("so the work ran once more, not twice", Joined(log), "work work")
    Safe("RunOrQueue(nil) uses the callback too", "RunOrQueue", true, nil, work)
    eq("nothing is left over", world:Registered() + world:Ticking() + #world.errors, 0)
    Sentinel.RestoreSecretStub(restore)
end

---------------------------------------------------------------------------
print("\n11. Holding and releasing queued work")
---------------------------------------------------------------------------
do
    for _, case in ipairs({
        { tier = "deferred", frame0 = "", later = "new" },
        { tier = "immediate", frame0 = "new", later = "new" },
    }) do
        local tier = case.tier
        local world, queue = NewWorld()
        local log = {}
        local task = Recorder(world, log)

        -- Runnable -> held.
        queue.Enqueue("k", task("old"), tier)
        eq(tier .. ": work queued out of combat ticks", world:Ticking(), 1)
        queue.Enqueue("k", task("new"), tier, true)
        eq(tier .. ": holding it parks OnUpdate", world:Ticking(), 0)
        eq(tier .. ": and keeps listening for combat end", world:Registered(), 1)
        world:Frames(5)
        eq(tier .. ": held work ignores ordinary frames", Joined(log), "")
        world:EnterCombat()
        world:LeaveCombat()
        eq(tier .. ": frame 0 of the next combat end", Joined(log), case.frame0)
        world:Frame()
        eq(tier .. ": runs once, latest callback only", Joined(log), case.later)
        eq(tier .. ": drained", world:Registered() + world:Ticking(), 0)

        -- Held -> runnable, with false as well as nil.
        for _, release in ipairs({ "false", "nil" }) do
            log = {}
            task = Recorder(world, log)
            queue.Enqueue("k", task("held"), tier, true)
            world:Frames(2)
            if release == "false" then
                queue.Enqueue("k", task("new"), tier, false)
            else
                queue.Enqueue("k", task("new"), tier)
            end
            eq(tier .. ": releasing with " .. release .. " starts OnUpdate", world:Ticking(), 1)
            world:Frame()
            eq(tier .. ": released work runs on the next frame", Joined(log), "new")
            eq(tier .. ": and drains", world:Registered() + world:Ticking(), 0)
        end
    end

    -- Holding one task leaves its neighbours running.
    local world, queue = NewWorld()
    local log = {}
    local task = Recorder(world, log)
    for _, key in ipairs({ "a", "b", "c" }) do queue.Enqueue(key, task(key)) end
    queue.Enqueue("b", task("b"), "deferred", true)
    world:Frame()
    eq("holding a task leaves the others in order", Joined(log), "a c")
    eq("the held one waits without ticking", tostring(queue.IsPending("b")) .. world:Ticking(), "true0")
    queue.Enqueue("d", task("d"))
    queue.Enqueue("b", task("b"))
    world:Frame()
    eq("a released task queues up behind later work", Joined(log), "a c d b")

    -- Promotion survives a hold, in both directions.
    log = {}
    task = Recorder(world, log)
    queue.Enqueue("up", task("up"), "deferred", true)
    queue.Enqueue("up", task("up"), "immediate", true)
    queue.Enqueue("stay", task("stay"), "immediate", true)
    queue.Enqueue("stay", task("stay"), "deferred", true)
    queue.Enqueue("fresh", task("fresh"), "immediate")
    queue.Enqueue("fresh", task("fresh"), "deferred", true)
    eq("changing a held task's tier does not release it", world:Ticking(), 0)
    world:EnterCombat()
    world:LeaveCombat()
    eq("a held task is promoted and never demoted", Joined(log), "up stay fresh")

    -- In combat the next combat end is the one everything waits for already.
    log = {}
    task = Recorder(world, log)
    world:EnterCombat()
    queue.Enqueue("x", task("x"), "immediate")
    queue.Enqueue("y", task("y"), "immediate")
    queue.Enqueue("x", task("x"), "immediate", true)
    world:LeaveCombat()
    eq("a hold in combat keeps the task's place", Joined(log), "x y")

    -- Inside a drain, a hold takes a task that is still due off this combat end.
    log = {}
    task = Recorder(world, log)
    world:EnterCombat()
    queue.Enqueue("first", task("first", 0, function() queue.Enqueue("late", task("late"), "deferred", true) end))
    queue.Enqueue("late", task("early"))
    world:LeaveCombat()
    world:Frames(3)
    eq("a hold from inside a drain postpones the task", Joined(log), "first")
    eq("without ticking", world:Ticking(), 0)
    world:EnterCombat()
    world:LeaveCombat()
    world:Frame()
    eq("until the next combat end", Joined(log), "first late")
    eq("everything drained", world:Registered() + world:Ticking(), 0)
end

---------------------------------------------------------------------------
print("\n12. A newer change beats the deferred tick")
---------------------------------------------------------------------------
do
    local world, queue = NewWorld()
    local ns = world.ns
    world:Load("core/backdrop_deferred.lua")
    local Set = ns.Addon.SafeSetBackdrop
    local function Plate()
        local plate = world:NewFrame()
        function plate:SetBackdrop(info)
            if world.combat or self.refuse then error("blocked") end
            self.info, self.writes = info, (self.writes or 0) + 1
        end
        function plate:SetBackdropColor(r) self.bg = r end
        function plate:SetBackdropBorderColor(r) self.border = r end
        return plate
    end
    local old, new = { "old" }, { "new" }

    local a, b = Plate(), Plate()
    world:EnterCombat()
    Set(a, old, { 1, 0, 0 }, { 1, 0, 0 })
    Set(b, old, { 1, 0, 0 }, { 1, 0, 0 })
    world:LeaveCombat()
    Set(a, new, { 0.5, 0, 0 }, { 0.5, 0, 0 })
    check("backdrops: the other frame's work is still queued", queue.IsPending("QUICore.Backdrops"))
    world:Frames(3)
    check("backdrops: the tick does not revert a newer write",
        a.info == new and a.border == 0.5 and a.bg == 0.5 and a.writes == 1)
    check("backdrops: and still serves the other frame", b.info == old and b.writes == 1)

    world:EnterCombat()
    Set(a, old)
    world:LeaveCombat()
    Set(a, nil)
    check("backdrops: a clear supersedes the last waiting frame", not queue.IsPending("QUICore.Backdrops"))
    eq("backdrops: which drops the listener and the tick", world:Registered() + world:Ticking(), 0)
    world:Frames(3)
    eq("backdrops: a cleared backdrop stays cleared", a.info, nil)

    world:EnterCombat()
    Set(b, new)
    world:LeaveCombat()
    b.refuse = true
    Set(b, old)
    b.refuse = nil
    check("backdrops: a write that failed supersedes nothing", queue.IsPending("QUICore.Backdrops"))
    world:Frame()
    check("backdrops: so the queued one still lands", b.info == new)

    world:EnterCombat()
    Set(b, old)
    world:LeaveCombat()
    b.refuse = true
    world:Frame()
    check("backdrops: a write refused after combat waits for the next combat end",
        b.info == new and queue.IsPending("QUICore.Backdrops") and world:Ticking() == 0)
    b.refuse = nil
    world:EnterCombat()
    world:LeaveCombat()
    world:Frame()
    check("backdrops: and lands there", b.info == old and not queue.IsPending("QUICore.Backdrops"))

    -- Chain pull: combat resumes before the tick. What is asked for then is newer
    -- than what still waits from the pull before.
    local function ChainPull(plate, first, second)
        plate.info, plate.border, plate.bg, plate.writes = "untouched", nil, nil, 0
        world:EnterCombat()
        Set(plate, unpack(first, 1, 3))
        world:LeaveCombat()
        eq("chain pull: the first request still waits when combat resumes",
            tostring(queue.IsPending("QUICore.Backdrops")) .. plate.writes, "true0")
        world:EnterCombat()
        Set(plate, unpack(second, 1, 3))
        world:Frames(3)
        eq("chain pull: nothing is set in combat", plate.writes, 0)
        eq("chain pull: both requests share one listener", world:Registered(), 1)
        world:LeaveCombat()
        world:Frames(3)
        eq("chain pull: one write settles both", plate.writes, 1)
        check("chain pull: nothing is left over", not queue.IsPending("QUICore.Backdrops")
            and next(ns.Addon.__pendingBackdrops) == nil and world:Registered() + world:Ticking() == 0)
    end
    ChainPull(a, { old, { 1, 0, 0 }, { 1, 0, 0 } }, { new, { 0.5, 0, 0 }, { 0.25, 0, 0 } })
    check("chain pull: the newer backdrop replaces the older one, colors included",
        a.info == new and a.border == 0.5 and a.bg == 0.25)
    ChainPull(a, { old, { 1, 0, 0 }, { 1, 0, 0 } }, { new })
    check("chain pull: a newer backdrop without colors drops the older colors",
        a.info == new and a.border == nil and a.bg == nil)
    ChainPull(a, { old, { 1, 0, 0 }, { 1, 0, 0 } }, {})
    check("chain pull: a newer clear wins", a.info == nil and a.border == nil and a.bg == nil)
    ChainPull(a, {}, { new, { 0.5, 0, 0 } })
    check("chain pull: and so does a backdrop after a clear", a.info == new and a.border == 0.5)

    -- The same within one fight, and for a write the client refused after the last one.
    world:EnterCombat()
    Set(a, old)
    Set(a, new)
    Set(b, old)
    Set(b, nil)
    world:LeaveCombat()
    a.refuse, b.refuse = true, true
    world:Frame()
    a.refuse, b.refuse = nil, nil
    check("backdrops: refused writes wait for the next combat end", queue.IsPending("QUICore.Backdrops"))
    world:EnterCombat()
    Set(a, nil)
    world:LeaveCombat()
    world:Frame()
    check("backdrops: a request in the next fight replaces the refused one", a.info == nil and b.info == nil)
    eq("backdrops: all settled", world:Registered() + world:Ticking(), 0)

    -- A waiting frame costs no new table per request.
    world:EnterCombat()
    Set(a, old)
    local colors = { 1, 0, 0 }
    local data = Local(Set, "_pendingBackdropData")[a]
    Set(a, new, colors, colors)
    check("backdrops: a repeated request reuses the waiting entry",
        Local(Set, "_pendingBackdropData")[a] == data and data.info == new and data.bgColor == colors)
    world:LeaveCombat()
    world:Frame()

    -- A frame without a size waits on its own poll. That poll can finish the last
    -- waiting frame as well.
    local late = Plate()
    late.width, late.height = 0, 0
    Set(late, old)
    late.width, late.height = 100, 20
    world:EnterCombat()
    Set(late, new)
    world:LeaveCombat()
    world.combat = true
    ns.CombatQueue.Enqueue("QUICore.Backdrops", function() error("stale backdrop task") end, "deferred", true)
    world.combat = false
    ns.Addon.__backdropUpdateHandler(ns.Addon.__backdropUpdateFrame, 1)
    check("backdrops: the size poll finished the frame", late.info ~= nil and next(ns.Addon.__pendingBackdrops) == nil)
    check("backdrops: and cancelled the queued task", not queue.IsPending("QUICore.Backdrops"))
    check("backdrops: with the request made in combat, the newer one", late.info == new)
    world:Frames(2)
    -- The poll gives up after 50 tries, counted from the latest request.
    local slow = Plate()
    slow.width, slow.height = 0, 0
    Set(slow, old)
    for _ = 1, 40 do ns.Addon.__backdropUpdateHandler(ns.Addon.__backdropUpdateFrame, 1) end
    Set(slow, new)
    for _ = 1, 40 do ns.Addon.__backdropUpdateHandler(ns.Addon.__backdropUpdateFrame, 1) end
    slow.width, slow.height = 100, 20
    ns.Addon.__backdropUpdateHandler(ns.Addon.__backdropUpdateFrame, 1)
    check("backdrops: a newer request restarts the size poll's count", slow.info == new)
    world.errors = {}

    -- Refused colors: login and world entry also run the recovery directly.
    local function Tinted()
        local frame = world:NewFrame()
        function frame:SetBackdropColor(r)
            if world.combat or self.refuse then error("blocked") end
            self.bg = r
        end
        return frame
    end
    local tinted = Tinted()
    world:EnterCombat()
    ns.Helpers.SetFrameBackdropColor(tinted, 0.5, 0, 0, 1)
    check("colors: a refused tint is queued", queue.IsPending("Helpers.BackdropColors"))
    world:LeaveCombat()
    ns.RecoverBackdropColors()
    eq("colors: a direct recovery restores the tint", tinted.bg, 0.5)
    check("colors: and cancels the queued one", not queue.IsPending("Helpers.BackdropColors"))
    eq("colors: leaving nothing registered", world:Registered() + world:Ticking(), 0)

    local other = Tinted()
    world:EnterCombat()
    ns.Helpers.SetFrameBackdropColor(tinted, 0.25, 0, 0, 1)
    world:LeaveCombat()
    other.refuse = true
    ns.Helpers.SetFrameBackdropColor(other, 0.75, 0, 0, 1)
    other.refuse = nil
    world:Frame()
    check("colors: a later failure does not hold back this combat end's work",
        tinted.bg == 0.25 and other.bg == 0.75, tostring(tinted.bg) .. " " .. tostring(other.bg))
end

-- Both Inspect modules on a stub InspectFrame. `prepare` runs before they load.
local function InspectWorld(prepare)
    local world, queue = NewWorld()
    local env, ns = world.env, world.ns
    for name in ([[HEAD NECK SHOULDER BACK CHEST WAIST LEGS FEET WRIST HAND FINGER1 FINGER2 TRINKET1 TRINKET2
        MAINHAND OFFHAND]]):gmatch("%S+") do
        env["INVSLOT_" .. name] = name
    end
    local settings = { enabled = true, inspectEnabled = true, inspectPanelScale = 1 }
    ns.QUI = { CharacterShared = { GetSettings = function() return settings end } }
    ns.SkinBase = { OnAddOnLoaded = function(_, callback) callback() end }
    ns.UIKit = { LayoutSingleLine = function() end, HidePanelTooltip = function() end }
    ns.SkinBase.GetClassTextRGB = function(color) return color.r, color.g, color.b end
    env.UnitGUID = function() return "Player-1" end
    env.GameTooltip = world:NewFrame()
    for name in ("HidePortraitFrameChrome ApplyChromeBackdrop CollectNumberedTabs SkinNormalLabel"):gmatch("%S+") do
        ns.SkinBase[name] = function() end
    end
    -- What one tab change costs.
    local calls = { width = 0, extended = 0, skin = 0 }
    ns.SkinBase.SkinTabGroup = function() calls.skin = calls.skin + 1 end
    local function Calls()
        local text = ("width %d, extended %d, skin %d"):format(calls.width, calls.extended, calls.skin)
        calls.width, calls.extended, calls.skin = 0, 0, 0
        return text
    end
    ns.SkinBase.GetWindowColors = function() return 1, 1, 1, 1, 0, 0, 0, 1 end
    local create = env.CreateFrame
    env.CreateFrame = function(kind, name, ...)
        local frame = create(kind, name, ...)
        if name == "QUI_InspectFrameBg_Skin" then
            function frame:ClearAllPoints() self.points = {} end
            function frame:SetPoint(point, ...) self.points[point] = { ... } end
            function frame:SetAllPoints(owner)
                self.points = { TOPLEFT = { owner, "TOPLEFT", 0, 0 }, BOTTOMRIGHT = { owner, "BOTTOMRIGHT", 0, 0 } }
            end
        end
        return frame
    end

    local inspect = world:NewFrame("Frame", "InspectFrame")
    inspect.shown, inspect.unit = false, "target"
    function inspect:SetWidth(width)
        assert(not world.combat, "SetWidth during combat")
        calls.width = calls.width + 1
        self.width, self.widest = width, math.max(width, self.widest or 0)
    end
    function inspect:SetScale(scale)
        assert(not world.combat, "SetScale during combat")
        self.scale = scale
    end
    function inspect:GetFrameLevel() return 1 end
    local tabs = {}
    for i = 1, 3 do tabs[i] = world:NewFrame("Button", "InspectFrameTab" .. i) end
    tabs[1].SetPoint = function(self, ...) self.point = { ... } end
    if prepare then prepare(env, inspect, tabs) end
    world:Load("modules/skinning/character_pane/inspect.lua")
    ns.Helpers.GetCore = function() return { db = { profile = { general = {}, character = settings } } } end
    world:Load("modules/skinning/frames/inspect.lua")
    local skinned, skinning = {}, env.QUI_InspectFrameSkinning
    local SetExtended = skinning.SetExtended
    skinning.SetExtended = function(extended)
        skinned.extended = extended
        calls.extended = calls.extended + 1
        SetExtended(extended)
    end
    -- How far the background really reaches below the frame.
    local TALLER = skinning.CONFIG.PANEL_HEIGHT_EXTENSION
    local function Overhang()
        local points = env.QUI_InspectFrameBg_Skin.points
        local first, last = points.TOPLEFT, points.BOTTOMRIGHT
        assert(first[1] == inspect and first[2] == "TOPLEFT" and first[3] == 0 and first[4] == 0)
        assert(last[1] == inspect and last[2] == "BOTTOMRIGHT" and last[3] == 0)
        return 0 - last[4]
    end
    -- How far the first tab, which carries the others, hangs below the frame.
    local function TabDrop()
        local point = tabs[1].point
        assert(point[1] == "BOTTOMLEFT" and point[2] == inspect and point[3] == "BOTTOMLEFT" and point[4] == 15)
        return 0 - point[5]
    end
    -- nil until the layout created it.
    local frameState = Local(inspect.hooks.OnShow[1], "frameState")
    local function ItemLevelShown()
        local state = frameState[inspect]
        return state and state.centerILvl and state.centerILvl:IsShown()
    end
    local SetScale = Local(inspect.hooks.OnShow[1], "SetInspectScaleDeferred")
    local config = Local(inspect.hooks.OnShow[1], "INSPECT_CONFIG")
    local WIDE, NORMAL, BASE = config.FRAME_TARGET_WIDTH, config.FRAME_DEFAULT_WIDTH, config.BASE_SCALE
    local KEY = "Inspect.CombatWork"

    local function Open()
        inspect.shown = true
        inspect:Run("OnShow")
    end
    local function Close()
        inspect.shown = false
        inspect:Run("OnHide")
    end
    return {
        world = world, queue = queue, env = env, ns = ns, settings = settings, inspect = inspect, tabs = tabs,
        skinned = skinned, skinning = skinning, Overhang = Overhang, SetScale = SetScale, Open = Open, Close = Close,
        TALLER = TALLER, WIDE = WIDE, NORMAL = NORMAL, BASE = BASE, KEY = KEY,
        Calls = Calls, TabDrop = TabDrop, ItemLevelShown = ItemLevelShown,
        Title = function() return frameState[inspect] or {} end,
    }
end

do
    local t = InspectWorld()
    local world, queue, env, ns, settings = t.world, t.queue, t.env, t.ns, t.settings
    local inspect, tabs, skinned, skinning = t.inspect, t.tabs, t.skinned, t.skinning
    local Overhang, SetScale, Open, Close = t.Overhang, t.SetScale, t.Open, t.Close
    local TALLER, WIDE, NORMAL, BASE, KEY = t.TALLER, t.WIDE, t.NORMAL, t.BASE, t.KEY

    Open()
    world:Frames(20)
    check("inspect: opens wide", inspect.width == WIDE and inspect.scale == BASE)
    eq("inspect: on the taller background", Overhang(), TALLER)
    eq("inspect: which is taller", TALLER, 50)

    world:EnterCombat()
    tabs[2]:Run("OnClick")
    check("inspect: a tab picked in combat waits", queue.IsPending(KEY))
    world:LeaveCombat()
    tabs[3]:Run("OnClick")
    eq("inspect: a newer tab applies at once", inspect.width, NORMAL)
    check("inspect: and cancels the queued one", not queue.IsPending(KEY))
    world:Frames(20)
    eq("inspect: the tick does not bring the old tab back", inspect.width, NORMAL)

    world:EnterCombat()
    tabs[3]:Run("OnClick")
    world:LeaveCombat()
    tabs[1]:Run("OnClick")
    check("inspect: the same the other way round", inspect.width == WIDE and not queue.IsPending(KEY))
    world:Frames(20)
    eq("inspect: and it stays", inspect.width, WIDE)

    world:EnterCombat()
    SetScale(2)
    check("inspect: a scale set in combat waits", queue.IsPending(KEY) and inspect.scale == BASE)
    world:LeaveCombat()
    SetScale(1.5)
    check("inspect: a newer scale cancels it", inspect.scale == 1.5 and not queue.IsPending(KEY))
    world:Frames(3)
    eq("inspect: the tick does not bring the old scale back", inspect.scale, 1.5)

    world:EnterCombat()
    SetScale(2)
    tabs[2]:Run("OnClick")
    world:LeaveCombat()
    tabs[3]:Run("OnClick")
    check("inspect: superseding the tab leaves the scale queued", queue.IsPending(KEY))
    world:Frame()
    check("inspect: which lands without the old tab", inspect.scale == 2 and inspect.width == NORMAL)

    -- Opened in combat: layout, tab and scale all wait. A tab picked before the
    -- tick has to survive the layout as well.
    Close()
    world:EnterCombat()
    Open()
    world:LeaveCombat()
    tabs[3]:Run("OnClick")
    settings.inspectPanelScale = 0.5
    check("inspect: the layout is still queued", queue.IsPending(KEY))
    world:Frames(20)
    eq("inspect: the queued layout keeps the newer tab's width", inspect.width, NORMAL)
    eq("inspect: and its chrome", skinned.extended, false)
    eq("inspect: down to the background", Overhang(), 0)
    eq("inspect: and reads the current scale", inspect.scale, BASE * 0.5)
    eq("inspect: all settled", world:Registered() + world:Ticking(), 0)

    -- A scale that lands after a newer tab repaints that tab's background, not the
    -- one of the tab before.
    Close()
    settings.inspectPanelScale = 1
    Open()
    world:Frames(20)
    world:EnterCombat()
    SetScale(1.25)
    tabs[2]:Run("OnClick")
    eq("inspect scale: the second tab is on the taller background", Overhang(), TALLER)
    world:LeaveCombat()
    tabs[3]:Run("OnClick")
    eq("inspect scale: the third one is not", Overhang(), 0)
    check("inspect scale: the scale still waits", queue.IsPending(KEY) and inspect.scale == BASE)
    world:Frame()
    check("inspect scale: the tick applies it", inspect.scale == 1.25 and not queue.IsPending(KEY))
    check("inspect scale: on the third tab", ns.InspectPane.GetCurrentTab() == 3 and inspect.width == NORMAL)
    eq("inspect scale: and leaves its background alone", Overhang(), 0)
    world:Frames(20)
    eq("inspect scale: for good", Overhang(), 0)
    SetScale(1.5)
    eq("inspect scale: a scale set on the third tab does too", Overhang(), 0)

    world:EnterCombat()
    SetScale(1.75)
    world:LeaveCombat()
    tabs[1]:Run("OnClick")
    world:Frame()
    check("inspect scale: back on the first tab", inspect.scale == 1.75 and inspect.width == WIDE)
    eq("inspect scale: the taller background stays", Overhang(), TALLER)
    settings.inspectEnabled = false
    SetScale(1)
    eq("inspect scale: without overlays there is no taller background", Overhang(), 0)
    settings.inspectEnabled = true
    SetScale(1)
    eq("inspect scale: with them there is", Overhang(), TALLER)
    local pane = ns.InspectPane
    ns.InspectPane = nil
    skinning.RefreshScale()
    eq("inspect scale: also before the pane has loaded", Overhang(), TALLER)
    ns.InspectPane = pane

    Close()
    world:EnterCombat()
    Open()
    check("inspect: opening in combat queues the layout", queue.IsPending(KEY))
    Close()
    check("inspect: closing withdraws it", not queue.IsPending(KEY))
    eq("inspect: and drops the listener", world:Registered(), 0)
    world:LeaveCombat()

    -- A roster change in combat moved the inspected player to another unit.
    env.UnitGUID = function(unit) return unit == "target" and "Player-1" or nil end
    Open()
    world:Frames(20)
    inspect.unit = "party1"
    world:EnterCombat()
    world:Fire("GROUP_ROSTER_UPDATE")
    check("inspect: a roster change in combat waits", queue.IsPending(KEY))
    world:LeaveCombat()
    world:Fire("GROUP_ROSTER_UPDATE")
    eq("inspect: the next one resolves the unit", inspect.unit, "target")
    check("inspect: and cancels the queued refresh", not queue.IsPending(KEY))
    eq("inspect: no errors", table.concat(world.errors, " | "), "")
end

-- Blizzard also switches the tab itself. It goes back to the first one when
-- INSPECT_READY finds no guild, and Forever's side tabs never click the tab buttons.
-- Both clients do it in InspectSwitchTabs (Blizzard_InspectUI.lua).
for _, client in ipairs({ "Retail", "Forever" }) do
    local function InspectClient(prepare)
        local guild = true
        local t = InspectWorld(function(env, inspect, tabs)
            function env.InspectSwitchTabs(id)
                inspect.selectedTab = id -- PanelTemplates_SetTab
            end
            inspect.selectedTab = 1
            if prepare then prepare(env, inspect, tabs) end
        end)
        local env, inspect = t.env, t.inspect
        -- Retail's tab buttons switch in their own OnClick, their hooks run after that.
        function t.Pick(id)
            env.InspectSwitchTabs(id)
            if client == "Retail" and t.tabs[id].hooks.OnClick then t.tabs[id]:Run("OnClick") end
        end
        function t.UpdateTabs()
            if not guild and inspect.selectedTab == 3 then env.InspectSwitchTabs(1) end
        end
        -- The inspected player leaves the guild, or its name was not there yet.
        function t.LoseGuild()
            guild = false
            t.world:Fire("INSPECT_READY", "Player-1")
            t.UpdateTabs()
            guild = true
        end
        -- InspectFrame_Show, then the INSPECT_READY that shows the frame.
        function t.Inspect()
            if inspect.shown then t.Close() end
            env.InspectSwitchTabs(1)
            t.Open()
            t.UpdateTabs()
        end
        -- Tab, width, background, tab buttons and item level all say the same.
        function t.On(what, id)
            local wide = id ~= 3
            eq(what .. ": the tab", t.ns.InspectPane.GetCurrentTab(), id)
            eq(what .. ": the width", inspect.width, wide and t.WIDE or t.NORMAL)
            eq(what .. ": the background", t.Overhang(), wide and t.TALLER or 0)
            eq(what .. ": the tab buttons", t.TabDrop(), wide and 81 or 30)
            local shown = t.ItemLevelShown()
            check(what .. ": the item level", shown == nil or shown == wide, shown)
        end
        function t.Settled(what, id, scale)
            t.world:Frames(20)
            t.On(what .. " settled", id)
            eq(what .. " settled: the item level is " .. (id ~= 3 and "shown" or "hidden"), t.ItemLevelShown(), id ~= 3)
            eq(what .. " settled: the scale", inspect.scale, scale or t.BASE)
            eq(what .. " settled: nothing waits", t.world:Registered() + t.world:Ticking(), 0)
            check(what .. " settled: nothing is queued", not t.queue.IsPending(t.KEY))
        end
        return t
    end

    local at = "inspect tabs, " .. client
    local t = InspectClient()
    local world, queue, env, settings, inspect = t.world, t.queue, t.env, t.settings, t.inspect

    -- The whole layout waits, the third tab is picked, and Blizzard leaves it again
    -- before the tick.
    world:EnterCombat()
    t.Inspect()
    t.Pick(3)
    check(at .. ": the layout waits", queue.IsPending(t.KEY) and inspect.width == 100)
    world:LeaveCombat()
    t.LoseGuild()
    check(at .. ": the layout still waits", queue.IsPending(t.KEY) and inspect.scale == nil)
    t.On(at .. ", layout: back on the first tab", 1)
    t.Settled(at .. ", layout", 1)
    eq(at .. ", layout: its chrome", t.skinned.extended, true)

    -- The same while still fighting.
    t.Close()
    world:EnterCombat()
    t.Inspect()
    t.Pick(3)
    t.LoseGuild()
    world:LeaveCombat()
    t.Settled(at .. ", layout in combat", 1)

    -- Between the tick and the timers it starts.
    t.Close()
    world:EnterCombat()
    t.Inspect()
    t.Pick(3)
    world:LeaveCombat()
    world:Frame()
    check(at .. ", late: the tick ran", not queue.IsPending(t.KEY))
    t.On(at .. ", late: on the third tab", 3)
    t.LoseGuild()
    t.On(at .. ", late: back on the first tab", 1)
    t.Settled(at .. ", late", 1)

    -- With the guild there, the third tab keeps the stock size.
    t.Close()
    world:EnterCombat()
    t.Inspect()
    t.Pick(3)
    world:LeaveCombat()
    t.LoseGuild()
    t.Pick(3)
    t.Settled(at .. ", third tab", 3)
    eq(at .. ", third tab: its chrome", t.skinned.extended, false)

    -- Only the scale waits.
    t.Inspect()
    t.Settled(at .. ", reopened", 1)
    world:EnterCombat()
    t.SetScale(1.25)
    world:LeaveCombat()
    t.Pick(3)
    t.On(at .. ", scale: on the third tab", 3)
    t.LoseGuild()
    check(at .. ", scale: the scale still waits", queue.IsPending(t.KEY) and inspect.scale == t.BASE)
    t.On(at .. ", scale: back on the first tab", 1)
    t.Settled(at .. ", scale", 1, 1.25)

    world:EnterCombat()
    t.SetScale(1.5)
    t.Pick(3)
    world:LeaveCombat()
    t.LoseGuild()
    t.Settled(at .. ", scale and tab", 1, 1.5)

    world:EnterCombat()
    t.SetScale(1.75)
    t.Pick(3)
    t.LoseGuild()
    check(at .. ", scale in combat: the tab waits", queue.IsPending(t.KEY) and inspect.scale == 1.5)
    world:LeaveCombat()
    t.Settled(at .. ", scale in combat", 1, 1.75)

    world:EnterCombat()
    t.SetScale(2)
    world:LeaveCombat()
    t.Pick(3)
    t.Settled(at .. ", scale on the third tab", 3, 2)
    t.SetScale(1)
    t.On(at .. ", scale set on the third tab", 3)

    -- With nothing queued.
    t.LoseGuild()
    t.On(at .. ", idle: back on the first tab", 1)
    t.Pick(3)
    t.Pick(2)
    t.On(at .. ", idle: on the second tab", 2)

    -- InspectFrame_Show selects the first tab on a hidden frame.
    t.Close()
    env.InspectSwitchTabs(1)
    eq(at .. ", hidden: keeps the stock width", inspect.width, t.NORMAL)
    world:EnterCombat()
    env.InspectSwitchTabs(1)
    check(at .. ", hidden: queues nothing", not queue.IsPending(t.KEY) and world:Registered() == 0)
    world:LeaveCombat()

    -- The Lite displays leave the frame at its stock size.
    settings.inspectEnabled, settings.inspectLiteShowPerSlot = false, true
    t.Inspect()
    env.InspectSwitchTabs(3)
    env.InspectSwitchTabs(1)
    world:Frames(20)
    eq(at .. ", lite: the stock width", inspect.width, t.NORMAL)
    eq(at .. ", lite: the stock background", t.Overhang(), 0)
    world:EnterCombat()
    env.InspectSwitchTabs(3)
    env.InspectSwitchTabs(1)
    check(at .. ", lite: queues nothing", not queue.IsPending(t.KEY))
    world:LeaveCombat()
    t.Close()
    settings.inspectEnabled, settings.enabled = true, false
    t.Open()
    env.InspectSwitchTabs(2)
    eq(at .. ", module off: the stock width", inspect.width, t.NORMAL)
    settings.enabled = true

    -- Real clicks too, on tabs that would otherwise move and resize things.
    settings.inspectEnabled = false
    t.Close()
    t.Inspect()
    world:Frames(20)
    t.Calls()
    for _, id in ipairs({ 3, 1, 2, 3, 2 }) do
        t.Pick(id)
        world:Frames(20)
        eq(at .. ", lite: clicking tab " .. id .. " keeps the stock width", inspect.width, t.NORMAL)
        eq(at .. ", lite: clicking tab " .. id .. " keeps the stock background", t.Overhang(), 0)
    end
    world:EnterCombat()
    t.Pick(3)
    t.Pick(1)
    check(at .. ", lite: clicks queue nothing", not queue.IsPending(t.KEY) and world:Registered() == 0)
    world:LeaveCombat()
    world:Frames(20)
    eq(at .. ", lite: clicks do no work", t.Calls(), "width 0, extended 0, skin 0")
    settings.inspectEnabled = true

    env.InspectFrame = nil
    eq(at .. ": without InspectFrame it is the first tab", t.ns.InspectPane.GetCurrentTab(), 1)
    eq(at .. ": no errors", table.concat(world.errors, " | "), "")

    -- The modules load while the third tab is open.
    t = InspectClient(function(_, frame) frame.shown, frame.selectedTab = true, 3 end)
    t.Settled(at .. ", loaded on the third tab", 3)
    t.LoseGuild()
    t.Settled(at .. ", loaded and left", 1)
    eq(at .. ", loaded: no errors", table.concat(t.world.errors, " | "), "")

    -- Closed on the third tab. The next player's item level is there from the start.
    t = InspectClient()
    t.Inspect()
    t.Settled(at .. ", first player", 1)
    t.Pick(3)
    t.Settled(at .. ", first player's guild", 3)
    t.Close()
    t.Inspect()
    eq(at .. ", second player: the item level", t.ItemLevelShown(), true)
    t.Settled(at .. ", second player", 1)
    t.Pick(3)
    t.Close()
    t.world:EnterCombat()
    t.Inspect()
    eq(at .. ", third player: the item level in combat", t.ItemLevelShown(), true)
    t.world:LeaveCombat()
    t.Settled(at .. ", third player", 1)

    -- One tab change is one layout, also by a real click.
    t.Calls()
    t.Pick(2)
    eq(at .. ", calls: the second tab", t.Calls(), "width 1, extended 1, skin 2")
    t.Pick(3)
    eq(at .. ", calls: the third tab", t.Calls(), "width 1, extended 1, skin 1")
    t.Pick(1)
    eq(at .. ", calls: the first tab", t.Calls(), "width 1, extended 1, skin 2")
    t.world:EnterCombat()
    t.Pick(2)
    eq(at .. ", calls: in combat", t.Calls(), "width 0, extended 1, skin 1")
    t.world:LeaveCombat()
    t.Settled(at .. ", calls", 2)
    eq(at .. ", calls: after combat", t.Calls(), "width 1, extended 1, skin 2")
    t.world:EnterCombat()
    t.Pick(3)
    eq(at .. ", in combat: the third tab hides the item level", t.ItemLevelShown(), false)
    t.Pick(1)
    eq(at .. ", in combat: the first tab shows it", t.ItemLevelShown(), true)
    t.world:LeaveCombat()
    t.Settled(at .. ", in combat", 1)

    -- Shown again on the third tab, without the InspectFrame_Show that leaves it.
    for _, combat in ipairs({ false, true }) do
        local what = at .. (combat and ", shown on the third tab in combat" or ", shown on the third tab")
        t.Close()
        t.inspect.selectedTab = 3
        if combat then t.world:EnterCombat() end
        t.inspect.widest = nil
        t.Open()
        eq(what .. ": no item level", t.ItemLevelShown(), false)
        if combat then t.world:LeaveCombat() end
        t.Settled(what, 3)
        eq(what .. ": never wide", t.inspect.widest, t.NORMAL)
        t.Inspect()
        t.Settled(what .. ", reopened", 1)
    end

    -- The third tab is picked before the layout first creates the item level.
    t = InspectClient()
    t.world:EnterCombat()
    t.Inspect()
    t.Pick(3)
    t.world:LeaveCombat()
    eq(at .. ", created on the third tab: not yet", t.ItemLevelShown(), nil)
    t.Settled(at .. ", created on the third tab", 3)
    t.Pick(2)
    t.On(at .. ", created on the third tab: and left", 2)
    eq(at .. ", created on the third tab: the item level comes back", t.ItemLevelShown(), true)
    t = InspectClient()
    t.Inspect()
    t.Pick(3)
    eq(at .. ", created without combat: not yet", t.ItemLevelShown(), nil)
    t.Settled(at .. ", created without combat", 3)
    eq(at .. ", created: no errors", table.concat(t.world.errors, " | "), "")

    -- The modules load in combat while a later tab is open.
    for id = 2, 3 do
        local what = at .. ", loaded in combat on tab " .. id
        t = InspectClient(function(_, frame)
            frame.shown, frame.selectedTab = true, id
            frame.world:EnterCombat()
        end)
        check(what .. ": the layout waits", t.queue.IsPending(t.KEY) and t.inspect.width == 100)
        t.world:LeaveCombat()
        t.world:Frame()
        check(what .. ": the tick ran", not t.queue.IsPending(t.KEY) and t.ItemLevelShown() == nil)
        t.On(what .. ", before the timers", id)
        t.Settled(what, id)
        eq(what .. ": without another width on the way", t.inspect.widest, id ~= 3 and t.WIDE or t.NORMAL)
        t.inspect.selectedTab = nil
        eq(what .. ": remembers it", t.ns.InspectPane.GetCurrentTab(), id)
        eq(what .. ": no errors", table.concat(t.world.errors, " | "), "")
    end
    for id = 2, 3 do
        t = InspectClient(function(_, frame) frame.shown, frame.selectedTab = true, id end)
        t.inspect.selectedTab = nil
        eq(at .. ", loaded on tab " .. id .. ": remembers it", t.ns.InspectPane.GetCurrentTab(), id)
    end

    -- Without a selectedTab the last switch counts.
    t = InspectClient(function(e, frame)
        frame.selectedTab = nil
        function e.InspectSwitchTabs() end
    end)
    t.Open()
    for id = 3, 1, -1 do
        t.env.InspectSwitchTabs(id)
        t.On(at .. ", untracked " .. id, id)
    end
end

-- Without InspectSwitchTabs the tab buttons are all there is to go by.
for _, switch in ipairs({ "missing", "no function" }) do
    local at = "inspect tabs, InspectSwitchTabs " .. switch
    local t = InspectWorld(function(env)
        if switch == "no function" then env.InspectSwitchTabs = {} end
    end)
    local world, inspect = t.world, t.inspect
    t.Open()
    world:Frames(20)
    t.Calls()
    for _, id in ipairs({ 2, 3, 1 }) do
        local wide = id ~= 3
        t.tabs[id]:Run("OnClick")
        eq(at .. ": tab " .. id, t.ns.InspectPane.GetCurrentTab(), id)
        eq(at .. ": its layout is applied once", t.Calls(), "width 1, extended 1, skin " .. (wide and 2 or 1))
        eq(at .. ": its width", inspect.width, wide and t.WIDE or t.NORMAL)
        eq(at .. ": its background", t.Overhang(), wide and t.TALLER or 0)
        eq(at .. ": its item level", t.ItemLevelShown(), wide)
    end
    t.Close()
    t.settings.inspectEnabled, t.settings.inspectLiteShowPerSlot = false, true
    t.Open()
    world:Frames(20)
    t.Calls()
    for id = 3, 1, -1 do t.tabs[id]:Run("OnClick") end
    world:EnterCombat()
    for id = 3, 1, -1 do t.tabs[id]:Run("OnClick") end
    check(at .. ", lite: clicks queue nothing", not t.queue.IsPending(t.KEY) and world:Registered() == 0)
    world:LeaveCombat()
    world:Frames(20)
    eq(at .. ", lite: clicks do no work", t.Calls(), "width 0, extended 0, skin 0")
    eq(at .. ", lite: the stock width", inspect.width, t.NORMAL)
    eq(at .. ", lite: the stock background", t.Overhang(), 0)
    eq(at .. ": no errors", table.concat(world.errors, " | "), "")
end
do
    local t = InspectWorld(function(env) env.InspectFrameTab2 = nil end)
    t.Open()
    t.tabs[3]:Run("OnClick")
    eq("inspect tabs, a missing button: the others still work", t.inspect.width, t.NORMAL)
end

-- The same with Blizzard's own InspectFrame code, character.lua's ScheduleUpdate and
-- a player to look at, so the texts and the timing are the real ones.
local INSPECT_UI = {
    Retail = "tests/framexml/Interface/AddOns/Blizzard_InspectUI/Mainline/Blizzard_InspectUI.lua",
    Forever = "tests/clients/forever/framexml/Interface/AddOns/Blizzard_InspectUI/Camelot/Blizzard_InspectUI.lua",
}
local PLAYER_A = { guid = "Player-A", name = "Anna", ilvl = 701, spec = "Arcane", item = "Hat of A" }
local PLAYER_B = { guid = "Player-B", name = "Bert", ilvl = 702, spec = "Frost", item = "Hat of B" }
local PLAYER_C = { guid = "Player-C", name = "Carl", ilvl = 703, spec = "Fire", item = "Hat of C" }

local function BlizzardInspectWorld(client, prepare)
    local function Nothing() end
    -- Who is behind which unit, and whose GUID addons may not read (true for everyone's).
    local units, secret = { target = PLAYER_A }, false
    local function Of(unit, field)
        local player = units[unit]
        return player and player[field]
    end
    local t = InspectWorld(function(env, inspect, tabs)
        local world = inspect.world
        local ns = world.ns
        local settings = ns.QUI.CharacterShared.GetSettings()
        settings.showInspectEnchants, settings.showInspectGems = false, false

        -- Client.
        env.UnitGUID = function(unit)
            if secret == true or secret and units[unit] == secret then return SECRET end
            return Of(unit, "guid")
        end
        env.UnitName = function(unit) return Of(unit, "name") end
        env.IsInRaid = function() return units.raid1 ~= nil end
        env.IsInGroup = function() return units.party1 ~= nil or units.party2 ~= nil end
        env.GetUnitName = env.UnitName
        env.UnitLevel = function() return 80 end
        env.UnitClass = function() return "Mage", "MAGE", 8 end
        env.RAID_CLASS_COLORS = { MAGE = { r = 0.25, g = 0.78, b = 0.92 } }
        env.UnitFactionGroup = function() return "Alliance" end
        env.GetInspectSpecialization = function(unit) return Of(unit, "ilvl") end -- the id does not matter
        env.GetSpecializationInfoByID = function(id)
            for _, player in ipairs({ PLAYER_A, PLAYER_B, PLAYER_C }) do
                if player.ilvl == id then return id, player.spec end
            end
        end
        env.GetInventoryItemLink = function(unit, slot) return slot == "HEAD" and Of(unit, "item") or nil end
        env.C_PaperDollInfo = {
            GetInspectItemLevel = function(unit) return Of(unit, "ilvl") end,
            GetInspectGuildInfo = function() return 0, 5, "Guild", "Realm" end,
        }
        env.C_Item = {
            GetItemInfo = function(link) return link end,
            GetItemQualityByID = function() return 4 end,
            GetItemQualityColor = function() return 1, 1, 1 end,
            GetDetailedItemLevelInfo = function(link)
                for _, player in ipairs({ PLAYER_A, PLAYER_B, PLAYER_C }) do
                    if player.item == link then return player.ilvl end
                end
            end,
        }
        env.CanInspect = function() return true end
        env.NotifyInspect, env.ClearInspectPlayer = Nothing, Nothing
        env.PlaySound, env.SOUNDKIT, env.SetPortraitTexture = Nothing, {}, Nothing
        env.UIPanelWindows = {}
        env.ShowUIPanel = function(frame) frame:Show() end
        env.HideUIPanel = function(frame) frame:Hide() end
        env.CreateFromMixins = function() return {} end
        env.GenerateClosure = function() return Nothing end
        env.InputUtil = {
            IsGamepadUIEnabled = function() return false end,
            RegisterForInterfaceTransitions = Nothing, RegisterGamepadSetup = Nothing,
            RegisterGamepadInit = Nothing, RegisterGamepadUninit = Nothing,
        }
        env.PanelTemplates_SetNumTabs = Nothing
        env.PanelTemplates_SetTab = function(frame, id) frame.selectedTab = id end
        env.PanelTemplates_GetSelectedTab = function(frame) return frame.selectedTab end
        env.PanelTemplates_EnableTab, env.PanelTemplates_DisableTab = Nothing, Nothing

        -- What the QUI modules need on top of InspectWorld.
        local data = {}
        ns.SkinBase.GetFrameData = function(frame, key) return data[frame] and data[frame][key] end
        ns.SkinBase.SetFrameData = function(frame, key, value)
            data[frame] = data[frame] or {}
            data[frame][key] = value
        end
        ns.SkinBase.RoundIconTexture, ns.SkinBase.ClampTextureHidden = Nothing, Nothing
        ns.UIKit.GetPixelSize = function() return 1 end
        ns.UIKit.CropIcon, ns.SkinBase.RoundBarTexture = Nothing, Nothing
        ns.SkinBase.SetExpandedPixelPoints, ns.SkinBase.SetBackdropColors = Nothing, Nothing
        dofile("tests/helpers/skin_bar_fill.lua")(ns)
        ns.Helpers.GetModuleDB = function() return settings end
        ns.Helpers.GetCore = function() return { db = { profile = { character = settings } } } end
        ns.Helpers.ApplyBarStyle = Nothing
        world:Load("modules/skinning/character_pane/character.lua")

        -- Blizzard_InspectUI.xml
        for i, name in ipairs({ "InspectPaperDollFrame", "InspectPVPFrame", "InspectGuildFrame" }) do
            local frame = world:NewFrame("Frame", name)
            frame.GetChildren, frame.shown = Nothing, i == 1
        end
        local slot = world:NewFrame("Button", "InspectHeadSlot")
        function slot:GetID() return "HEAD" end
        function slot:GetFrameLevel() return 1 end
        slot.GetNormalTexture, slot.GetRegions = Nothing, Nothing
        inspect.ModeTabs = client == "Forever" and { Tabs = {} } or nil
        for i, key in ipairs({ "CharacterTab", "PvPTab", "GuildTab" }) do
            local button = tabs[i]
            if inspect.ModeTabs then
                button = world:NewFrame("Frame")
                button.Icon = button:CreateTexture()
                inspect.ModeTabs.Tabs[i], inspect.ModeTabs[key] = button, button
            end
            function button:GetID() return i end
        end
        local title = world:NewFrame("FontString")
        function inspect:GetTitleText() return title end
        function inspect:SetTitle(name) self.header = name end
        inspect.SetPortraitToUnit = Nothing
        function inspect:Show()
            if self.shown then return end
            self.shown = true
            self.scripts.OnShow(self)
            if self.hooks.OnShow then self:Run("OnShow") end
        end
        function inspect:Hide()
            if not self.shown then return end
            self.shown = false
            self.scripts.OnHide(self)
            if self.hooks.OnHide then self:Run("OnHide") end
        end
        -- Blizzard's own code may read every GUID.
        world:Load(INSPECT_UI[client], setmetatable({ UnitGUID = function(unit) return Of(unit, "guid") end },
            { __index = env, __newindex = env }))
        for name, method in pairs(env.InspectFrameMixin) do inspect[name] = method end
        for _, script in ipairs({ "OnEvent", "OnShow", "OnHide" }) do inspect:SetScript(script, inspect[script]) end
        inspect.width = 338
        inspect:OnLoad()
        if prepare then prepare(env, inspect) end
    end)
    local env, world, inspect = t.env, t.world, t.inspect

    -- Every ScheduleUpdate ends in this one. Split by whether there was a title yet.
    local pane = t.ns.QUI.InspectPane
    local Update = pane.UpdateInspectFrame
    t.updates = { untitled = 0, titled = 0 }
    pane.UpdateInspectFrame = function()
        local kind = t.Title().centerILvl and "titled" or "untitled"
        t.updates[kind] = t.updates[kind] + 1
        Update()
    end
    function t.Updates()
        local text = ("%d without title, %d with"):format(t.updates.untitled, t.updates.titled)
        t.updates.untitled, t.updates.titled = 0, 0
        return text
    end

    function t.Target(player) units.target = player end
    function t.Units(map) units = map end
    function t.Secret(who) secret = who end
    -- InspectUnit("target"), then the answer in the same frame.
    function t.Request(player)
        t.Target(player)
        env.InspectFrame_Show("target")
    end
    function t.Ready(player)
        world:Fire("INSPECT_READY", (player or units.target).guid)
    end
    function t.Inspect(player)
        t.Request(player)
        world:Frame(t.Ready)
    end
    -- With `early` QUI hears of the answers before Blizzard, who otherwise comes first.
    local answers = world.listeners.INSPECT_READY
    assert(answers[1] == inspect and #answers == 2)
    local addon = answers[2]
    function t.Order(early)
        answers[1], answers[2] = early and addon or inspect, early and inspect or addon
    end
    -- Name, spec and item level at the top. nil before the layout created them.
    function t.Texts()
        local state = t.Title()
        if not state.centerILvl then return nil end
        return (state.ilvlDisplay.text.text or "") .. "/" .. (state.ilvlDisplay.specText.text or "")
            .. "/" .. (state.centerILvl.text.text or "")
    end
    local overlay = Local(inspect.hooks.OnShow[1], "inspectOverlays")
    local slots = Local(inspect.hooks.OnShow[1], "frameState")
    function t.Slot()
        local head, border = overlay.HEAD, (slots[env.InspectHeadSlot] or {}).borderFrame
        return (head and head:IsShown() and head.itemName.text .. " " .. head.itemLevel.text or "no overlay")
            .. (border and border:IsShown() and ", border" or ", no border")
    end
    return t
end

local EMPTY_TITLE = "//"
local function TitleOf(player)
    return ("%s/80 %s MAGE/|cffffffff%.1f|r"):format(player.name, player.spec, player.ilvl)
end
local function SlotOf(player) return ("%s %d, border"):format(player.item, player.ilvl) end

for _, client in ipairs({ "Retail", "Forever" }) do
    local at = "inspect title, " .. client

    -- Opens Inspect, fights from frame `enter` to frame `leave` (before it opened if
    -- `enter` is 0) with `ahead` slow tasks in front of its layout.
    local function OpenedAround(enter, leave, ahead)
        local t = BlizzardInspectWorld(client)
        local world = t.world
        local function Fight()
            world.combat = true
            for i = 1, ahead do
                t.queue.Enqueue("ahead" .. i, function() world.clock = world.clock + 2.01 end, "deferred")
            end
        end
        if enter == 0 then Fight() end
        t.Inspect(PLAYER_A)
        for frame = 1, leave - 1 do world:Frame(frame == enter and Fight or nil) end
        world:LeaveCombat()
        return t
    end

    -- 217 ms: combat ends. 350 ms: the update of OnShow. 433 ms: the title.
    local t = OpenedAround(3, 13, 6)
    local world = t.world
    check(at .. ": the layout waits behind the other tasks", t.queue.IsPending(t.KEY) and t.queue.IsPending("ahead6"))
    world:Frames(12)
    eq(at .. ": the updates are over", #world.timers, 1)
    eq(at .. ": before there is a title", t.Texts(), nil)
    world:Frame()
    eq(at .. ": which starts out empty", t.Texts(), EMPTY_TITLE)
    eq(at .. ": the updates so far", t.Updates(), "2 without title, 0 with")
    world:Frames(4)
    eq(at .. ": and is filled", t.Texts(), TitleOf(PLAYER_A))
    eq(at .. ": by one more update", t.Updates(), "0 without title, 1 with")
    eq(at .. ": the item level is shown", t.ItemLevelShown(), true)
    eq(at .. ": the head slot", t.Slot(), SlotOf(PLAYER_A))
    world:Frames(60)
    eq(at .. ": no update starts another", t.Updates(), "0 without title, 0 with")
    eq(at .. ": no timer is left", #world.timers, 0)

    -- The title exists now, the usual updates fill it.
    t.Inspect(PLAYER_B)
    world:Frames(60)
    eq(at .. ", next player", t.Texts(), TitleOf(PLAYER_B))
    eq(at .. ", next player: only the usual updates", t.Updates(), "0 without title, 2 with")
    eq(at .. ", next player: the head slot", t.Slot(), SlotOf(PLAYER_B))
    eq(at .. ": no errors", table.concat(world.errors, " | "), "")

    -- Every order of combat end, layout and updates.
    local blank, late, early = {}, 0, 0
    for _, enter in ipairs({ 0, 1, 5 }) do
        for _, leave in ipairs({ 6, 7, 10, 13, 16, 19, 22, 30, 60 }) do
            for _, ahead in ipairs({ 0, 3, 6, 9 }) do
                t = OpenedAround(enter, leave, ahead)
                t.world:Frames(60)
                if t.updates.untitled == 2 then late = late + 1 else early = early + 1 end
                local got = tostring(t.Texts()) .. ", " .. t.Slot() .. ", " .. #t.world.errors .. " errors"
                if got ~= TitleOf(PLAYER_A) .. ", " .. SlotOf(PLAYER_A) .. ", 0 errors" then
                    blank[#blank + 1] = ("%d-%d behind %d: %s"):format(enter, leave, ahead, got)
                end
            end
        end
    end
    eq(at .. ", any order: always filled", table.concat(blank, " | "), "")
    check(at .. ", any order: with titles before and after the last update", late > 20 and early > 20,
        late .. " after, " .. early .. " before")

    -- Without combat.
    t = BlizzardInspectWorld(client)
    t.Inspect(PLAYER_A)
    t.world:Frames(60)
    eq(at .. ", no combat", t.Texts(), TitleOf(PLAYER_A))
    eq(at .. ", no combat: the updates", t.Updates(), "1 without title, 2 with")

    -- The third tab hides the item level, it is there on the way back.
    t = OpenedAround(3, 13, 6)
    t.env.InspectSwitchTabs(3)
    t.world:Frames(60)
    check(at .. ", third tab: filled but hidden", t.Texts() == TitleOf(PLAYER_A) and t.ItemLevelShown() == false)
    t.env.InspectSwitchTabs(1)
    eq(at .. ", third tab: shown on the first one", t.ItemLevelShown(), true)

    -- Closed before the layout's timer: a hidden frame gets no texts, the next player does.
    t = OpenedAround(3, 13, 0)
    t.world:Frames(2)
    t.inspect:Hide()
    t.world:Frames(60)
    eq(at .. ", closed early: nothing to show", t.Texts(), EMPTY_TITLE)
    t.Inspect(PLAYER_B)
    t.world:Frames(60)
    eq(at .. ", closed early: the next player", t.Texts(), TitleOf(PLAYER_B))

    -- INSPECT_READY can reach QUI later than the layout.
    t = BlizzardInspectWorld(client)
    t.Request(PLAYER_A)
    t.inspect:Show()
    t.world:Frames(60)
    eq(at .. ", data still missing", t.Texts(), EMPTY_TITLE)
    t.world:Frame(t.Ready)
    t.world:Frames(60)
    eq(at .. ", data there", t.Texts(), TitleOf(PLAYER_A))
    -- The unit turns into someone else while Inspect stays open.
    t.Target(PLAYER_B)
    t.ns.QUI.CharacterShared.ScheduleUpdate()
    t.world:Frames(5)
    eq(at .. ", data of someone else", t.Texts(), EMPTY_TITLE)

    -- Lite has no title of its own.
    t = BlizzardInspectWorld(client)
    t.settings.inspectEnabled, t.settings.inspectLiteShowPerSlot = false, true
    t.world.combat = true
    t.Inspect(PLAYER_A)
    t.world:LeaveCombat()
    t.world:Frames(60)
    eq(at .. ", lite: no title", t.Texts(), nil)
    eq(at .. ", lite: only the usual updates", t.Updates(), "2 without title, 0 with")
    t.inspect:Hide()
    eq(at .. ", lite: no errors", table.concat(t.world.errors, " | "), "")

    -- One player's texts never show up for the next one, whatever tab and state
    -- Inspect was closed in.
    for _, tab in ipairs({ 1, 2, 3 }) do
        for _, combat in ipairs({ false, true }) do
            local what = ("%s, reopened from tab %d%s"):format(at, tab, combat and " in combat" or "")
            t = BlizzardInspectWorld(client)
            t.Inspect(PLAYER_A)
            t.world:Frames(60)
            t.env.InspectSwitchTabs(tab)
            t.world:Frames(20)
            eq(what .. ": the first player", t.Texts(), TitleOf(PLAYER_A))
            eq(what .. ": the first player's item level", t.ItemLevelShown(), tab ~= 3)
            if combat then t.world:EnterCombat() end
            t.inspect:Hide()
            t.world:Frames(5)
            local seen = {}
            t.Inspect(PLAYER_B)
            for frame = 0, 2 do
                seen[#seen + 1] = t.Texts()
                eq(what .. ": frame " .. frame .. " has room for the item level", t.ItemLevelShown(), true)
                t.world:Frame()
            end
            eq(what .. ": empty until the first update", table.concat(seen, " "), "// // //")
            t.world:Frames(2)
            eq(what .. ": then the second player", t.Texts(), TitleOf(PLAYER_B))
            t.world:Frames(60)
            eq(what .. ": for good", t.Texts(), TitleOf(PLAYER_B))
            eq(what .. ": no errors", table.concat(t.world.errors, " | "), "")
        end
    end

    -- The third tab is picked while Inspect is still hidden, and it opens in combat.
    -- Its frame keeps the stock size, so the background must not reach below it.
    for _, how in ipairs({ "opened", "opened before the pane is there", "loaded" }) do
        local what = ("inspect background, %s, %s on the third tab"):format(client, how)
        if how == "loaded" then
            t = BlizzardInspectWorld(client, function(env, frame)
                env.InspectFrame_Show("target")
                env.InspectSwitchTabs(3)
                frame:Show()
                frame.world.combat = true
            end)
        else
            t = BlizzardInspectWorld(client)
            t.Request(PLAYER_A)
            t.env.InspectSwitchTabs(3)
            t.world:EnterCombat()
            local pane = t.ns.InspectPane
            if how ~= "opened" then t.ns.InspectPane = nil end
            t.world:Frame(t.Ready)
            t.ns.InspectPane = pane
        end
        check(what .. ": it is", t.inspect.shown and t.inspect.selectedTab == 3 and t.world.combat)
        eq(what .. ": the stock background", t.Overhang(), 0)
        t.world:Frames(30)
        eq(what .. ": for all of the fight", t.Overhang(), 0)
        eq(what .. ": in the stock width", t.inspect.width, t.NORMAL)
        t.world:LeaveCombat()
        eq(what .. ": when it ends", t.Overhang(), 0)
        t.world:Frame()
        eq(what .. ": after the tick", t.Overhang(), 0)
        t.world:Frames(60)
        eq(what .. ": and after the layout", t.Overhang(), 0)
        eq(what .. ": still in the stock width", t.inspect.width, t.NORMAL)
        t.env.InspectSwitchTabs(1)
        eq(what .. ": the first tab has the taller one", t.Overhang(), t.TALLER)
        eq(what .. ": no errors", table.concat(t.world.errors, " | "), "")
    end
    t = BlizzardInspectWorld(client)
    t.Inspect(PLAYER_A)
    eq("inspect background, " .. client .. ", opened on the first tab: the taller one at once", t.Overhang(), t.TALLER)
    for tab = 1, 2 do
        t = BlizzardInspectWorld(client, function(env, frame)
            env.InspectFrame_Show("target")
            env.InspectSwitchTabs(tab)
            frame:Show()
        end)
        eq(("inspect background, %s, loaded on tab %d: the taller one"):format(client, tab), t.Overhang(), t.TALLER)
        t.inspect:Hide()
        t.settings.inspectEnabled, t.settings.inspectLiteShowPerSlot = false, true
        t.Inspect(PLAYER_A)
        eq(("inspect background, %s, lite on tab %d: the stock one"):format(client, tab), t.Overhang(), 0)
    end
end

-- The roster changes while Inspect is open. InspectFrame.unit has to stay in combat and
-- belongs to someone else until the queued refresh has run, whatever asks for it before.
for _, client in ipairs({ "Retail", "Forever" }) do
    local at = "inspect roster, " .. client
    local A, B, C = PLAYER_A, PLAYER_B, PLAYER_C

    local function Shown(t)
        return ("%s, %s, on %s"):format(tostring(t.Texts()), t.Slot(), tostring(t.inspect.unit))
    end
    local function ShownFor(player, unit) return ("%s, %s, on %s"):format(TitleOf(player), SlotOf(player), unit) end
    local function Errors(t) return table.concat(t.world.errors, " | ") end

    -- Inspects `player` on `unit`, with the answer in the next frame.
    local function Inspect(t, player, unit)
        t.env.InspectFrame_Show(unit)
        t.world:Frame(function() t.Ready(player) end)
    end
    local function Move(t, units)
        t.Units(units)
        t.world:Fire("GROUP_ROSTER_UPDATE")
    end
    local function Fight(t, units)
        t.world:Fire("PLAYER_REGEN_DISABLED")
        t.world.combat = true
        if units then Move(t, units) end
    end

    -- Anna is inspected in combat. The layout runs when it ends, and `delay` frames after
    -- it created the title the next pull starts with a roster change.
    local function ChainPull(units, unit, delay, moved)
        local t = BlizzardInspectWorld(client)
        t.Units(units)
        t.world.combat = true
        Inspect(t, A, unit)
        t.world:LeaveCombat()
        local left
        while left ~= 0 do
            t.world:Frame(function()
                if t.Title().centerILvl then left = (left or delay + 1) - 1 end
                if left == 0 then Fight(t, moved) end
            end)
        end
        return t
    end
    local TOGETHER, SWAPPED = { party1 = A, party2 = B }, { party1 = B, party2 = A }

    -- The pull 33 ms after the title, just before the update that is to fill it.
    local t = ChainPull(TOGETHER, "party1", 2, SWAPPED)
    check(at .. ": the refresh waits", t.queue.IsPending(t.KEY) and t.inspect.unit == "party1")
    t.world:Frames(10)
    eq(at .. ": nothing of either player in combat", t.Texts() .. t.Slot(), "//no overlay, border")
    t.world:LeaveCombat()
    t.world:Frames(60)
    eq(at .. ": the inspected player is back after it", Shown(t), ShownFor(A, "party2"))
    eq(at .. ": also in Blizzard's title", t.inspect.header, "Anna")
    check(at .. ": all settled", not t.queue.IsPending(t.KEY) and #t.world.timers == 0)
    eq(at .. ": no errors", Errors(t), "")

    -- Every pull from 0 to 67 ms after the title, every length, with and without slow
    -- tasks that hold the refresh up after combat, and wherever the player went.
    for _, move in ipairs({
        { "swapped", TOGETHER, "party1", SWAPPED, "party2" },
        { "unit left empty", TOGETHER, "party1", { party2 = A }, "party2" },
        { "replaced", TOGETHER, "party1", { party1 = C, party2 = B, party3 = A }, "party3" },
        { "only the target", TOGETHER, "party1", { party1 = B, target = A }, "target" },
        { "raid", { raid1 = A, raid2 = B }, "raid1", { raid1 = B, raid2 = A }, "raid2" },
        { "party to raid", TOGETHER, "party1", { party1 = B, raid1 = B, raid2 = C, raid3 = A }, "raid3" },
        { "not moved", TOGETHER, "party1", { party1 = A, party2 = C }, "party1" },
    }) do
        local wrong, foreign, cases = {}, {}, 0
        for delay = 0, 4 do
            for _, length in ipairs({ 1, 2, 4, 12 }) do
                for _, ahead in ipairs({ 0, 6 }) do
                    t = ChainPull(move[2], move[3], delay, move[4])
                    local world = t.world
                    local function Watch(frames)
                        for _ = 1, frames do
                            local text = t.Texts()
                            if text ~= EMPTY_TITLE and text ~= TitleOf(A) then foreign[#foreign + 1] = text end
                            world:Frame()
                        end
                    end
                    -- The queue is first in, first out: these go in front of a new entry.
                    t.queue.Cancel(t.KEY)
                    for i = 1, ahead do
                        t.queue.Enqueue("ahead" .. i, function() world.clock = world.clock + 2.01 end, "deferred")
                    end
                    world:Fire("GROUP_ROSTER_UPDATE")
                    Watch(length - 1)
                    world:LeaveCombat()
                    Watch(60)
                    cases = cases + 1
                    local got = Shown(t) .. ", " .. #world.errors .. " errors"
                    if got ~= ShownFor(A, move[5]) .. ", 0 errors" then
                        wrong[#wrong + 1] = ("%d ms, %d frames behind %d: %s"):format(delay * 1000 / 60, length, ahead, got)
                    end
                end
            end
        end
        local what = at .. ", " .. move[1]
        eq(what .. ": followed in all " .. cases .. " cases", table.concat(wrong, " | "), "")
        eq(what .. ": nobody else is shown", table.concat(foreign, " | "), "")
    end

    -- An inspected player who is gone is not replaced by whoever has the unit now.
    t = ChainPull(TOGETHER, "party1", 1, { party1 = B })
    t.world:Frames(10)
    t.world:LeaveCombat()
    t.world:Frames(60)
    eq(at .. ", gone: nobody", Shown(t), "//, no overlay, border, on party1")

    -- Later in the fight, long after the title was filled.
    local function Open(units, unit)
        local w = BlizzardInspectWorld(client)
        w.Units(units or TOGETHER)
        Inspect(w, A, unit or "party1")
        w.world:Frames(60)
        assert(Shown(w) == ShownFor(A, unit or "party1"), Shown(w))
        w.world:Frame(function() Fight(w) end)
        return w
    end
    local function Update(w)
        w.ns.QUI.CharacterShared.ScheduleUpdate()
        w.world:Frames(5)
    end
    local function End(w)
        w.world:LeaveCombat()
        w.world:Frames(60)
        return Shown(w)
    end
    for _, count in ipairs({ 1, 3 }) do
        t = Open()
        Move(t, SWAPPED)
        for _ = 1, count do Update(t) end
        eq(("%s, %d updates in combat: nothing of the wrong player"):format(at, count), t.Texts() .. t.Slot(),
            "//no overlay, border")
        eq(("%s, %d updates in combat: followed"):format(at, count), End(t), ShownFor(A, "party2"))
    end
    t = Open()
    Move(t, SWAPPED)
    Update(t)
    Move(t, { party1 = C, party2 = B, party3 = A })
    Update(t)
    eq(at .. ", moved twice: followed", End(t), ShownFor(A, "party3"))
    t = Open()
    Move(t, SWAPPED)
    Update(t)
    Move(t, TOGETHER)
    Update(t)
    eq(at .. ", moved back: shown again in combat", Shown(t), ShownFor(A, "party1"))
    t.inspect.header = "Bert"
    eq(at .. ", moved back: and after it", End(t), ShownFor(A, "party1"))
    eq(at .. ", moved back: Blizzard's title too", t.inspect.header, "Anna")

    -- The next pull comes before the refresh had its turn, or in the middle of it.
    t = Open()
    Move(t, SWAPPED)
    t.world:LeaveCombat()
    t.world:Frame(function() Fight(t) end)
    check(at .. ", pulled again: the refresh waits on", t.queue.IsPending(t.KEY) and t.inspect.unit == "party1")
    Update(t)
    eq(at .. ", pulled again: followed", End(t), ShownFor(A, "party2"))
    for _, moves in ipairs({ true, false }) do
        t = Open()
        t.SetScale(2)
        Move(t, moves and SWAPPED or TOGETHER)
        local RefreshScale, pulled = t.skinning.RefreshScale, false
        t.skinning.RefreshScale = function()
            RefreshScale()
            if not pulled then
                pulled = true
                Fight(t)
            end
        end
        t.world:LeaveCombat()
        t.world:Frame()
        local what = ("%s, pulled by the flush, %s"):format(at, moves and "moved" or "not moved")
        check(what .. ": it was", pulled and t.world.combat)
        eq(what .. ": the unit stays in combat", t.inspect.unit, "party1")
        eq(what .. ": the refresh waits for the next end", t.queue.IsPending(t.KEY), moves)
        Update(t)
        eq(what .. ": followed", End(t), ShownFor(A, moves and "party2" or "party1"))
        eq(what .. ": no errors", Errors(t), "")
    end
    -- The same pull between a roster change without combat and the timers it starts.
    t = Open()
    t.world:LeaveCombat()
    Move(t, { party1 = B })
    t.world:Frame(function()
        Fight(t)
        t.Units(SWAPPED)
    end)
    t.world:Frames(12)
    check(at .. ", found again in combat: the refresh waits", t.queue.IsPending(t.KEY) and t.inspect.unit == "party1")
    Update(t)
    eq(at .. ", found again in combat: followed", End(t), ShownFor(A, "party2"))

    -- GUIDs that addons may not read for a while.
    t = Open()
    Move(t, SWAPPED)
    t.Secret(true)
    Update(t)
    eq(at .. ", secret GUIDs: nothing in combat", t.Texts(), EMPTY_TITLE)
    t.Secret(false)
    eq(at .. ", secret GUIDs: followed", End(t), ShownFor(A, "party2"))
    local function OpenSecret()
        local w = BlizzardInspectWorld(client)
        w.Units(TOGETHER)
        w.world.combat = true
        w.env.InspectFrame_Show("party1")
        w.Secret(true)
        w.inspect:Show()
        return w
    end
    t = OpenSecret()
    t.Ready(A)
    t.Secret(false)
    Move(t, SWAPPED)
    Update(t)
    eq(at .. ", secret when it opened: followed by the answer", End(t), ShownFor(A, "party2"))
    t = OpenSecret()
    t.Ready(A)
    Move(t, SWAPPED)
    t.Secret(false)
    t.Ready(C)
    End(t)
    eq(at .. ", secret when it opened: not by a later one", t.inspect.unit, "party2")
    -- Nothing known yet when the refresh was queued: the first readable GUID counts.
    t = OpenSecret()
    Move(t, TOGETHER)
    t.Secret(false)
    Update(t)
    Move(t, SWAPPED)
    End(t)
    eq(at .. ", secret when it opened: followed once readable", t.inspect.unit, "party2")
    t.world:Frame(function() t.Ready(A) end)
    t.world:Frames(10)
    eq(at .. ", secret when it opened: and shown with the answer", Shown(t), ShownFor(A, "party2"))

    -- Someone else is inspected on purpose while the refresh waits, in combat or in the
    -- frames after it. InspectFrame_Show closes the frame first.
    for _, combat in ipairs({ true, false }) do
        local what = at .. (combat and ", next player in combat" or ", next player before the refresh")
        t = Open()
        Move(t, SWAPPED)
        if not combat then t.world:LeaveCombat() end
        t.env.InspectFrame_Show("party1")
        check(what .. ": the old refresh is gone", not t.queue.IsPending(t.KEY))
        t.world:Frame(function() t.Ready(B) end)
        t.world:Frames(30)
        eq(what .. ": shown", t.Texts() .. ", " .. t.Slot(), TitleOf(B) .. ", " .. SlotOf(B))
        if combat then End(t) else t.world:Frames(60) end
        eq(what .. ": for good", Shown(t), ShownFor(B, "party1"))
        eq(what .. ": no errors", Errors(t), "")
    end

    -- NotifyInspect without closing it. The answer makes Blizzard show the player who has
    -- the unit now, so it is that player from here on.
    t = Open()
    Move(t, SWAPPED)
    Update(t)
    t.inspect.header = "Anna"
    t.world:Frame(function() t.Ready(B) end)
    t.world:Frames(5)
    eq(at .. ", new answer: shown in combat", t.Texts() .. ", " .. t.Slot(), TitleOf(B) .. ", " .. SlotOf(B))
    eq(at .. ", new answer: and after it", End(t), ShownFor(B, "party1"))
    eq(at .. ", new answer: Blizzard's title too", t.inspect.header, "Bert")
    t = Open()
    Move(t, SWAPPED)
    t.world:Frame(function() t.Ready(B) end)
    Move(t, TOGETHER)
    Update(t)
    eq(at .. ", new answer, moved again: followed", End(t), ShownFor(B, "party2"))

    -- Other addons ask for the whole group. Those answers do not count.
    t = Open()
    t.Ready(B)
    Move(t, SWAPPED)
    Update(t)
    eq(at .. ", older answer: followed", End(t), ShownFor(A, "party2"))
    t = Open()
    Move(t, { party1 = B, party2 = C, party3 = A })
    t.Ready(C)
    Update(t)
    t.Ready(A)
    Update(t)
    eq(at .. ", answers for others: nothing of the wrong player", t.Texts(), EMPTY_TITLE)
    eq(at .. ", answers for others: followed", End(t), ShownFor(A, "party3"))

    -- Without a refresh to wait for, the frame keeps showing whoever has the unit.
    t = Open({ focus = A, party2 = B }, "focus")
    t.Units({ focus = B, party2 = A })
    Update(t)
    eq(at .. ", new focus: nothing without an answer", Shown(t), "//, no overlay, border, on focus")
    Move(t, { focus = B, party2 = A })
    End(t)
    eq(at .. ", new focus: the frame stays with it", t.inspect.unit, "focus")

    -- Hiding the whole interface hides the frame as well, but IsShown stays true.
    t = Open()
    t.inspect:OnHide()
    t.inspect:Run("OnHide")
    t.Units({ target = C, party1 = B, party2 = A })
    t.Ready(B)
    t.world:Fire("GROUP_ROSTER_UPDATE")
    check(at .. ", interface hidden: a refresh waits", t.queue.IsPending(t.KEY))
    t.Units({ target = A, party1 = B, party2 = C })
    t.inspect:OnShow()
    t.inspect:Run("OnShow")
    End(t)
    eq(at .. ", interface hidden: opens with the current target", t.inspect.unit, "target")
    t.world:Frame(function() t.Ready(A) end)
    t.world:Frames(10)
    eq(at .. ", interface hidden: and shows it", Shown(t), ShownFor(A, "target"))
    eq(at .. ", interface hidden: no errors", Errors(t), "")

    -- Shown again it has no unit, so nobody is inspected. The last answer does not change that.
    t = Open()
    t.world:LeaveCombat()
    t.inspect:OnHide()
    t.inspect:Run("OnHide")
    t.Units({ party2 = C })
    t.Ready(C)
    t.world:Frame()
    t.inspect:OnShow()
    t.inspect:Run("OnShow")
    Move(t, { party2 = C })
    t.world:Frames(30)
    eq(at .. ", interface hidden, answered for the group: the frame gets no unit", t.inspect.unit, nil)

    -- Without combat the refresh runs at once, a frame later and 0.2 s later (12 frames).
    -- The GUID can stay unreadable until the last one, and an update in these frames must
    -- not take whoever has the unit now for the inspected player.
    local function Calm(units, unit)
        local w = Open(units, unit)
        w.world:LeaveCombat()
        return w
    end
    t = Calm()
    Move(t, SWAPPED)
    eq(at .. ", no combat: moved at once", t.inspect.unit, "party2")
    for _, who in ipairs({ "the player", "everyone", "nobody there" }) do
        local wrong, foreign, cases = {}, {}, 0
        for _, move in ipairs({
            { SWAPPED, "party2", { party1 = B } },
            { { party1 = C, party2 = B, party3 = A }, "party3", { party1 = C, party2 = B } },
            { { party1 = A, party2 = C }, "party1", { party2 = C } },
        }) do
            for _, frames in ipairs({ 1, 5, 11 }) do
                for _, update in ipairs({ -3, 0, 3, 6 }) do
                    t = Calm()
                    local world, frame = t.world, -3 -- the roster changes at 0
                    local function Watch(count)
                        for _ = 1, count do
                            if frame == update then t.ns.QUI.CharacterShared.ScheduleUpdate() end
                            frame = frame + 1
                            world:Frame()
                            local text = t.Texts()
                            if text ~= EMPTY_TITLE and text ~= TitleOf(A) then foreign[#foreign + 1] = text end
                        end
                    end
                    Watch(3)
                    if who == "nobody there" then
                        Move(t, move[3])
                    else
                        t.Secret(who == "everyone" or A)
                        Move(t, move[1])
                    end
                    Watch(frames)
                    t.Secret(false)
                    t.Units(move[1])
                    Watch(60)
                    cases = cases + 1
                    local got = Shown(t) .. ", " .. #world.errors .. " errors"
                    if got ~= ShownFor(A, move[2]) .. ", 0 errors" then
                        wrong[#wrong + 1] = ("%d frames, update at %d: %s"):format(frames, update, got)
                    end
                end
            end
        end
        local what = ("%s, no combat, %s for some frames"):format(at, who)
        eq(what .. ": followed in all " .. cases .. " cases", table.concat(wrong, " | "), "")
        eq(what .. ": nobody else is shown", table.concat(foreign, " | "), "")
    end
    -- The queue brings the update after combat a frame later than the event did. That is
    -- where the roster changes again.
    for _, who in ipairs({ A, true }) do
        for frames = 1, 11, 5 do
            t = Open()
            Move(t, SWAPPED)
            t.world:Frames(5)
            t.world:LeaveCombat()
            t.world:Frames(4)
            t.Secret(who)
            Move(t, { party1 = B, party3 = A })
            t.world:Frames(frames)
            t.Secret(false)
            t.world:Frames(60)
            eq(("%s, changed again after combat, %s for %d frames: followed"):format(at,
                who == A and "unreadable" or "all unreadable", frames), Shown(t), ShownFor(A, "party3"))
        end
    end
    -- The next change comes before the last retry of this one, which must not end the search.
    t = Calm()
    t.Secret(A)
    Move(t, SWAPPED)
    t.world:Frames(8)
    Move(t, { party1 = B, party3 = A })
    t.world:Frames(5)
    Update(t)
    t.Secret(false)
    t.world:Frames(30)
    eq(at .. ", changed twice: followed", Shown(t), ShownFor(A, "party3"))
    -- The next pull comes before it. The unit has to stay, so the queue takes over.
    t = Calm()
    t.Secret(A)
    Move(t, SWAPPED)
    t.world:Frame(function() Fight(t) end)
    Update(t)
    t.Secret(false)
    t.world:Frames(12)
    check(at .. ", pulled before the last retry: the refresh waits",
        t.queue.IsPending(t.KEY) and t.inspect.unit == "party1")
    Update(t)
    eq(at .. ", pulled before the last retry: followed", End(t), ShownFor(A, "party2"))

    -- The player left the group. Nobody is shown for them, and after the last retry the
    -- unit counts for itself again.
    local function Leave()
        local w = Calm()
        Move(w, { party1 = B })
        Update(w)
        eq(at .. ", left: nobody", Shown(w), "//, no overlay, border, on party1")
        return w
    end
    t = Leave()
    t.world:Frames(8)
    eq(at .. ", left: no timer is left", #t.world.timers, 0)
    Update(t)
    eq(at .. ", left: still nobody", Shown(t), "//, no overlay, border, on party1")
    Move(t, { party2 = B })
    t.world:Frames(30)
    eq(at .. ", left: the unit counts after the last retry", t.inspect.unit, "party2")
    t.world:Frame(function() t.Ready(B) end)
    t.world:Frames(10)
    eq(at .. ", left: and is shown with its answer", Shown(t), ShownFor(B, "party2"))
    eq(at .. ", left: no errors", Errors(t), "")
    for _, frames in ipairs({ 0, 30 }) do
        local what = ("%s, left, next player %d frames later"):format(at, frames)
        t = Leave()
        t.world:Frames(frames)
        Inspect(t, B, "party1")
        t.world:Frames(5)
        eq(what .. ": shown at once", t.Texts() .. ", " .. t.Slot(), TitleOf(B) .. ", " .. SlotOf(B))
        Move(t, SWAPPED)
        t.world:Frames(60)
        eq(what .. ": for good", Shown(t), ShownFor(B, "party1"))
        eq(what .. ": no errors", Errors(t), "")
    end

    -- The search ends early when the player is found or somebody else is inspected. From
    -- then on the frame shows whoever has the unit, also before the last retry.
    for _, frames in ipairs({ 0, 1, 6 }) do
        t = Calm({ focus = A, party2 = B }, "focus")
        Move(t, { focus = A, party2 = B })
        t.world:Frames(frames)
        t.Units({ focus = B, party2 = A })
        t.Ready(C) -- the answer for somebody else, but it looks at the unit
        t.world:Frames(30)
        eq(("%s, found, then a new focus after %d frames: the frame stays with it"):format(at, frames),
            t.inspect.unit, "focus")
    end
    t = Calm({ focus = A }, "focus")
    Move(t, { focus = B })
    t.world:Frame(function() t.Ready(B) end)
    t.world:Frames(4)
    eq(at .. ", new answer before the last retry: shown", Shown(t), ShownFor(B, "focus"))
    t.Ready(C)
    t.Units({ focus = C })
    Update(t)
    eq(at .. ", new answer before the last retry: and the next focus", Shown(t), ShownFor(C, "focus"))

    -- The same when the whole interface was hidden and shown in between.
    t = Calm()
    Move(t, { party1 = B, target = B })
    t.world:Frame()
    t.inspect:OnHide()
    t.inspect:Run("OnHide")
    Update(t)
    t.Ready(C)
    t.Units({ target = C })
    Update(t)
    eq(at .. ", hidden before the last retry: shows the target", t.Texts(), TitleOf(C))
    t = Calm()
    t.inspect:OnHide()
    t.inspect:Run("OnHide")
    Move(t, { party1 = B })
    t.Target(A)
    t.inspect:OnShow()
    t.inspect:Run("OnShow")
    t.Ready(C)
    t.Units({ target = C })
    Update(t)
    eq(at .. ", shown before the last retry: shows the target", t.Texts(), TitleOf(C))
    eq(at .. ", shown before the last retry: no errors", Errors(t), "")

    -- Inspect opens on Anna in party1 while `who` cannot be read (true: nobody can).
    -- With `early` QUI hears of the answer before Blizzard shows the frame with it.
    local function OpenUnread(w, who, early)
        w.Order(early)
        w.env.InspectFrame_Show("party1")
        w.Secret(who)
        w.Ready(A)
        assert(w.inspect.shown)
    end
    local function Unread(units, who, early)
        local w = BlizzardInspectWorld(client)
        w.Units(units)
        OpenUnread(w, who, early)
        return w
    end
    local function Order(early) return early and "answered first" or "opened first" end

    -- An answer that finds the frame hidden, like the one a tooltip asked for, is not a
    -- session with the target. It costs no update either.
    t = BlizzardInspectWorld(client)
    t.Units({ target = C, party1 = A, party2 = B })
    t.Ready(C)
    t.env.InspectFrame = nil
    t.Ready(C)
    t.env.InspectFrame = t.inspect
    t.world:Frames(10)
    eq(at .. ", answer while hidden: no update", t.Updates(), "0 without title, 0 with")
    Fight(t)
    OpenUnread(t, true)
    Move(t, { target = C, party1 = A, party2 = B })
    t.Secret(false)
    Update(t)
    eq(at .. ", answer while hidden: the next player stays in combat", t.inspect.unit, "party1")
    eq(at .. ", answer while hidden: and after it", End(t), ShownFor(A, "party1"))
    -- Closed right after the layout created the title, its last timer still reads the target.
    for _, target in ipairs({ C, A }) do
        local what = ("%s, closed during the layout, %s is the target"):format(at, target.name)
        t = BlizzardInspectWorld(client)
        t.Units({ target = target, party1 = A, party2 = B })
        Inspect(t, B, "party2")
        while not t.Title().centerILvl do t.world:Frame() end
        t.inspect:Hide()
        t.Ready(target) -- for a tooltip
        t.world:Frames(5)
        eq(what .. ": it does", Local(t.inspect.hooks.OnShow[1], "inspectSessionGUID"), target.guid)
        eq(what .. ": but the target is not shown", Local(t.inspect.hooks.OnShow[1], "currentInspectGUID"), nil)
        Fight(t)
        OpenUnread(t, true)
        Move(t, { target = target, party1 = B, party2 = A })
        t.Secret(false)
        Update(t)
        eq(what .. ": the next player is followed", End(t), ShownFor(A, "party2"))
        eq(what .. ": no errors", Errors(t), "")
    end

    -- The layout asks for an update right after the roster changed, and the next pull comes
    -- a frame later. Until now nobody could read the player, only the answer names her.
    for _, early in ipairs({ false, true }) do
        for _, frames in ipairs({ 1, 5, 20 }) do
            local what = ("%s, never read, %s, %d frames of combat"):format(at, Order(early), 5 + frames)
            t = Unread(TOGETHER, A, early)
            while not t.Title().centerILvl do t.world:Frame() end
            t.world:Frame(function() Move(t, SWAPPED) end)
            t.world:Frame(function() Fight(t) end)
            t.world:Frames(5)
            eq(what .. ": nobody else is shown", t.Texts(), EMPTY_TITLE)
            t.Secret(false)
            t.world:Frames(frames)
            eq(what .. ": followed", End(t), ShownFor(A, "party2"))
            eq(what .. ": no errors", Errors(t), "")
        end
        -- The change is only seen by the last retry of the inspect before this one, and in
        -- combat. Then the queued refresh is the first that needs the session.
        local what = ("%s, never read, %s, found by an older retry"):format(at, Order(early))
        t = Calm()
        Move(t, TOGETHER)
        t.world:Frames(7)
        t.inspect:Hide()
        OpenUnread(t, true, early)
        t.world:Frame(function() Fight(t) end)
        t.Units(SWAPPED)
        t.world:Frames(3)
        t.Secret(false)
        t.world:Frames(3)
        check(what .. ": the refresh waits", t.inspect.unit == "party1"
            and Local(t.inspect.hooks.OnShow[1], "pendingInspectRosterRefresh"))
        Update(t)
        eq(what .. ": nobody else is shown", t.Texts() .. t.Slot(), "//no overlay, border")
        eq(what .. ": followed", End(t), ShownFor(A, "party2"))
        eq(what .. ": no errors", Errors(t), "")
    end
    -- The next answers are for others, who are easier to find.
    for _, combat in ipairs({ true, false }) do
        local what = ("%s, never read, others answer %s"):format(at, combat and "in combat" or "without combat")
        t = Unread({ target = C, party1 = A, party2 = B }, A)
        if combat then t.world:Frame(function() Fight(t) end) end
        t.Ready(C)
        t.Ready(B)
        Move(t, { target = C, party1 = B, party2 = A })
        Update(t)
        eq(what .. ": the unit stays", t.inspect.unit, "party1")
        t.Secret(false)
        End(t)
        eq(what .. ": followed", t.inspect.unit, "party2")
        t.Ready(A)
        t.world:Frames(10)
        eq(what .. ": and shown with the next answer", Shown(t), ShownFor(A, "party2"))
        eq(what .. ": no errors", Errors(t), "")
    end
    -- Whatever else Blizzard's frame hears of does not name the player, nor does an answer that
    -- cannot be read itself.
    for _, event in ipairs({ { "UNIT_NAME_UPDATE", "party1" }, { "INSPECT_READY", SECRET } }) do
        for _, early in ipairs({ true, false }) do
            local what = ("%s, never read, %s first, %s"):format(at, event[1], Order(early))
            t = OpenSecret()
            t.Order(early)
            t.world:Fire(event[1], event[2])
            t.Ready(A)
            Move(t, SWAPPED)
            t.Secret(false)
            End(t)
            eq(what .. ": followed", t.inspect.unit, "party2")
            eq(what .. ": no errors", Errors(t), "")
        end
    end
    -- An answer counts once, whoever hears of it first.
    for _, early in ipairs({ true, false }) do
        t = BlizzardInspectWorld(client)
        t.Order(early)
        t.Units({ focus = A })
        Inspect(t, A, "focus")
        t.world:Frames(60)
        eq(("%s, %s: shown"):format(at, Order(early)), Shown(t), ShownFor(A, "focus"))
        t.Units({ focus = B })
        Update(t)
        t.Updates()
        t.Ready(C)
        t.world:Frames(10)
        eq(("%s, %s: no update for somebody else's"):format(at, Order(early)), t.Updates(), "0 without title, 0 with")
        t.Units({ focus = A })
        Update(t)
        eq(("%s, %s: not again without another one"):format(at, Order(early)), t.Texts(), EMPTY_TITLE)
    end
    -- The unit Inspect was opened with stays, here only the frame knows it.
    t = BlizzardInspectWorld(client)
    t.Units({ target = A, party2 = A })
    t.env.InspectFrame_Show("target")
    t.Secret(true)
    t.inspect:Show()
    t.Ready(A)
    Move(t, { target = A, party2 = A })
    t.Secret(false)
    t.world:Frames(60)
    eq(at .. ", never read, opened with the target: keeps it", Shown(t), ShownFor(A, "target"))
    -- While the whole interface is hidden the frame has no unit, but IsShown stays true.
    t = Calm()
    t.inspect:OnHide()
    t.inspect:Run("OnHide")
    t.Units({ target = C, party1 = A, party2 = B })
    t.Ready(C)
    t.world:Frames(5)
    eq(at .. ", answer with the interface hidden: counts for the target", t.Texts(), TitleOf(C))
    -- With the frame on the screen before QUI loaded, only the last known answer is there.
    t = BlizzardInspectWorld(client, function(env, frame)
        frame.world.ns._lastInspectReadyGUID = A.guid
        env.InspectFrame_Show("target")
        frame:Show()
    end)
    t.world:Frames(5)
    eq(at .. ", answered before QUI loaded: updated at once", t.Updates(), "1 without title, 0 with")
    t.world:Frames(60)
    eq(at .. ", answered before QUI loaded: shown", Shown(t), ShownFor(A, "target"))

    -- The queue comes a frame after combat, just when the player cannot be found. The
    -- first retry comes a frame later, the last one after 0.2 s.
    for _, opened in ipairs({ 12, 60 }) do
        for _, how in ipairs({ "unreadable", "absent" }) do
            for _, frames in ipairs({ 1, 2, 12 }) do
                local what = ("%s, open for %d frames, %s for %d after combat"):format(at, opened, how, frames)
                t = BlizzardInspectWorld(client)
                t.Units(TOGETHER)
                Inspect(t, A, "party1")
                t.world:Frames(opened)
                Fight(t, SWAPPED)
                t.world:Frames(5)
                t.world:LeaveCombat()
                t.ns.QUI.CharacterShared.ScheduleUpdate()
                if how == "absent" then t.Units({ party1 = B }) else t.Secret(A) end
                local foreign = {}
                for _ = 1, frames do
                    t.world:Frame()
                    local text = t.Texts() or EMPTY_TITLE
                    if text ~= EMPTY_TITLE and text ~= TitleOf(A) then foreign[#foreign + 1] = text end
                end
                eq(what .. ": nobody else is shown", table.concat(foreign, " | "), "")
                eq(what .. ": the unit stays", t.inspect.unit, "party1")
                t.Secret(false)
                t.Units(SWAPPED)
                t.world:Frame()
                eq(what .. ": the first retry", t.inspect.unit, frames == 1 and "party2" or "party1")
                t.world:Frames(60)
                eq(what .. ": followed", Shown(t), ShownFor(A, "party2"))
                eq(what .. ": no timer is left", #t.world.timers, 0)
                eq(what .. ": no errors", Errors(t), "")
            end
        end
    end
    -- Found by the queue, there is nothing to try again: the unit counts for itself.
    t = Open({ focus = A, party2 = B }, "focus")
    Move(t, { focus = A, party2 = B })
    t.world:LeaveCombat()
    t.world:Frame()
    t.Units({ focus = B, party2 = A })
    t.Ready(C)
    t.world:Frames(30)
    eq(at .. ", found by the queue, then a new focus: the frame stays with it", t.inspect.unit, "focus")
    -- Without the player the unit counts for itself, but only after the last retry.
    t = Open()
    Move(t, { party1 = B })
    t.world:LeaveCombat()
    t.world:Frames(5)
    Update(t)
    eq(at .. ", left in combat: nobody", Shown(t), "//, no overlay, border, on party1")
    t.world:Frames(10)
    Update(t)
    Move(t, { party2 = B })
    t.world:Frames(30)
    eq(at .. ", left in combat: the unit counts after the last retry", t.inspect.unit, "party2")
    -- With the module off there is nothing to look for.
    t = Open()
    Move(t, SWAPPED)
    t.settings.enabled = false
    t.world:LeaveCombat()
    t.world:Frame()
    eq(at .. ", module off: no retry", #t.world.timers, 0)

    -- The next pull comes before the last retry, and nobody tells of the roster again. The
    -- search goes back to the queue and starts over, as often as it takes.
    for _, from in ipairs({ "the queue", "the event" }) do
        local what = ("%s, pulled while %s tries again"):format(at, from)
        t = Open()
        if from == "the queue" then Move(t, SWAPPED) end
        t.world:LeaveCombat()
        t.Secret(A)
        if from == "the queue" then t.world:Frame() else Move(t, SWAPPED) end
        for pull = 1, 3 do
            t.world:Frames(4)
            t.world:Frame(function() Fight(t) end)
            check(what .. ": pull " .. pull .. " has a retry left", not t.queue.IsPending(t.KEY) and #t.world.timers > 0)
            t.world:Frames(12)
            check(what .. ": pull " .. pull .. " hands it to the queue",
                t.queue.IsPending(t.KEY) and t.inspect.unit == "party1")
            Update(t)
            eq(what .. ": pull " .. pull .. " shows nobody else", t.Texts(), EMPTY_TITLE)
            t.world:LeaveCombat()
            t.world:Frame()
            check(what .. ": pull " .. pull .. " ends in another try", not t.queue.IsPending(t.KEY)
                and t.inspect.unit == "party1")
        end
        t.Secret(false)
        t.world:Frames(60)
        eq(what .. ": followed", Shown(t), ShownFor(A, "party2"))
        check(what .. ": all settled", not t.queue.IsPending(t.KEY) and #t.world.timers == 0)
        eq(what .. ": no errors", Errors(t), "")
    end
    -- The last retry hands over nothing if the player was found, the module is off or the
    -- frame is hidden (its OnHide is not hooked if the frame is not skinned).
    for _, why in ipairs({ "found before", "found by it", "module off", "hidden" }) do
        t = Calm()
        if why ~= "found before" then t.Secret(A) end
        Move(t, why:find("found") and TOGETHER or SWAPPED)
        t.world:Frames(2)
        t.world:Frame(function() Fight(t) end)
        if why == "found before" then t.Secret(A) end
        if why == "found by it" then t.Secret(false) end
        if why == "module off" then t.settings.enabled = false end
        if why == "hidden" then t.inspect.shown = false end
        t.world:Frames(12)
        check(at .. ", pulled before the last retry, " .. why .. ": nothing waits", not t.queue.IsPending(t.KEY))
    end
    -- The same pull in the middle of the flush, before it looks for the player.
    t = Open()
    t.SetScale(2)
    Move(t, SWAPPED)
    local RefreshScale = t.skinning.RefreshScale
    t.skinning.RefreshScale = function()
        RefreshScale()
        t.skinning.RefreshScale = RefreshScale
        t.Secret(A)
        Fight(t)
    end
    t.world:LeaveCombat()
    t.world:Frame()
    check(at .. ", pulled by the flush, unreadable: the refresh waits", t.world.combat and t.queue.IsPending(t.KEY))
    eq(at .. ", pulled by the flush, unreadable: without a retry", #t.world.timers, 0)
    t.Secret(false)
    eq(at .. ", pulled by the flush, unreadable: followed", End(t), ShownFor(A, "party2"))

    -- The player moved in combat and is also the target, the focus or under the mouse when
    -- the queue looks for them. That does not last, the group unit does.
    for _, alias in ipairs({ "target", "focus", "mouseover" }) do
        for _, raid in ipairs({ false, true }) do
            local first, second = raid and "raid1" or "party1", raid and "raid2" or "party2"
            local function Units(one, two, other) return { [first] = one, [second] = two, [alias] = other } end
            local function Point(player)
                t.Units(Units(B, A, player))
                if alias == "target" then t.world:Fire("PLAYER_TARGET_CHANGED") end
            end
            local what = ("%s, %s after combat, in %s"):format(at, alias, raid and "raid" or "party")
            t = Open(Units(A, B), first)
            Move(t, Units(B, A))
            t.world:LeaveCombat()
            Point(A)
            t.world:Frame()
            eq(what .. ": the group unit", t.inspect.unit, second)
            t.world:Frames(5)
            Point(alias ~= "mouseover" and C or nil)
            check(what .. ": the frame stays open", t.inspect.shown)
            Update(t)
            t.world:Frames(60)
            eq(what .. ": still shown", Shown(t), ShownFor(A, second))
            eq(what .. ": no errors", Errors(t), "")
        end
        -- The unit Inspect was opened with stays as long as it is the player's.
        t = Open({ party1 = A, party2 = B, [alias] = A }, alias)
        Move(t, { party1 = B, party2 = A, [alias] = A })
        eq(("%s, opened with %s: keeps it"):format(at, alias), End(t), ShownFor(A, alias))
    end
    -- Without a group unit they are what is left, the longest lasting one first.
    for _, units in ipairs({ { "target", "focus", "mouseover" }, { "focus", "mouseover" }, { "mouseover" } }) do
        local map = { party1 = B }
        for _, unit in ipairs(units) do map[unit] = A end
        t = Open()
        Move(t, map)
        eq(("%s, not in the group, %s: followed"):format(at, table.concat(units, " and ")), End(t), ShownFor(A, units[1]))
    end

    -- Every later answer is for somebody else, whichever way QUI got to know the first one.
    -- Anna moves while she still cannot be read, then nothing but her answer names her.
    local WITH_TARGET, WITH_TARGET_SWAPPED = { target = C, party1 = A, party2 = B }, { target = C, party1 = B, party2 = A }
    local function SwapUnread(w, what, combat)
        if combat then w.world:Frame(function() Fight(w) end) end
        w.Ready(C)
        Move(w, WITH_TARGET_SWAPPED)
        Update(w)
        eq(what .. ": the unit stays", w.inspect.unit, "party1")
        w.Secret(false)
        if combat then w.world:LeaveCombat() end
        w.world:Frames(60)
        eq(what .. ": followed", w.inspect.unit, "party2")
        w.Units({ target = B, party1 = B, party2 = A })
        w.world:Fire("PLAYER_TARGET_CHANGED")
        check(what .. ": open with the next target", w.inspect.shown)
        w.Ready(A)
        w.world:Frames(10)
        eq(what .. ": and shown with the next answer", Shown(w), ShownFor(A, "party2"))
        eq(what .. ": no errors", Errors(w), "")
    end
    -- QUI loads while Blizzard already shows the frame for `unit`. The last answer was for
    -- `answered`, and only the players in `readable` can be read, by unit.
    local function LoadOpened(unit, answered, readable)
        local UnitGUID
        local w = BlizzardInspectWorld(client, function(env, frame)
            frame.world.ns._lastInspectReadyGUID = answered.guid
            env.InspectFrame_Show(unit)
            UnitGUID = env.UnitGUID
            env.UnitGUID = function(of) return readable[of] and readable[of].guid or SECRET end
            frame:Show()
        end)
        w.env.UnitGUID = UnitGUID
        return w
    end
    for _, combat in ipairs({ false, true }) do
        for _, who in ipairs({ A, true }) do
            local when = ("%s, %s"):format(who == A and "unreadable" or "all unreadable", combat and "combat" or "no combat")
            for _, early in ipairs({ true, false }) do
                SwapUnread(Unread(WITH_TARGET, who, early), ("%s, never read, %s, %s, a later answer"):format(at,
                    Order(early), when), combat)
                -- The answer for a tooltip comes after InspectUnit, but before the one for
                -- Inspect. In the same frame only Blizzard knows which of them it was.
                for frames = 0, 2 do
                    t = BlizzardInspectWorld(client)
                    t.Order(early)
                    t.Units(WITH_TARGET)
                    t.env.InspectFrame_Show("party1")
                    t.Secret(who)
                    t.Ready(C)
                    t.world:Frames(frames)
                    check(at .. ", somebody else's answer: does not open the frame", not t.inspect.shown)
                    t.Ready(A)
                    SwapUnread(t, ("%s, never read, %s, %s, %d frames after somebody else's"):format(at, Order(early),
                        when, frames), combat)
                end
            end
            t = LoadOpened("party1", A, {})
            t.Units(WITH_TARGET)
            t.Secret(who)
            SwapUnread(t, ("%s, never read, answered before QUI loaded, %s"):format(at, when), combat)
        end
    end
    -- In the same frame, but for a frame without a unit or while the unit could be read.
    for _, before in ipairs({ true, false }) do
        t = BlizzardInspectWorld(client)
        t.Units(WITH_TARGET)
        if before then t.Ready(C) end
        t.env.InspectFrame_Show("party1")
        if not before then t.Ready(C) end
        OpenUnread(t, true)
        SwapUnread(t, ("%s, never read, somebody else's answer %s InspectUnit"):format(at, before and "before" or "after"))
    end
    -- The last answer before QUI loaded was for the target, who can be read. The player cannot,
    -- so it was not theirs.
    t = LoadOpened("party1", C, { target = C })
    t.Units(WITH_TARGET)
    t.Secret(A)
    Move(t, WITH_TARGET_SWAPPED)
    Update(t)
    t.Secret(false)
    t.world:Frames(60)
    eq(at .. ", loaded with the target's answer: does not go there", t.inspect.unit, "party1")
    -- A frame whose player can be read keeps it for whoever has the unit next.
    t = LoadOpened("focus", C, { focus = A, target = C })
    t.Units({ focus = A, target = C })
    t.world:Frames(30)
    eq(at .. ", loaded with the target's answer: not shown for the focus", Shown(t), "//, no overlay, border, on focus")
    t.Units({ focus = C, target = C })
    Update(t)
    eq(at .. ", loaded with the target's answer: shown when it is the focus", Shown(t), ShownFor(C, "focus"))
    -- Shown some frames after the answer. If the player can be read by now, it still counts.
    t = BlizzardInspectWorld(client)
    t.Units(TOGETHER)
    t.env.InspectFrame_Show("party1")
    t.Secret(A)
    t.inspect:UnregisterEvent("INSPECT_READY")
    t.Ready(A)
    t.Secret(false)
    t.world:Frames(3)
    t.inspect:Show()
    t.world:Frames(60)
    eq(at .. ", shown after the answer: with it", Shown(t), ShownFor(A, "party1"))
    -- Not if it was for somebody else, who has the unit by now.
    t = BlizzardInspectWorld(client)
    t.Units(TOGETHER)
    t.env.InspectFrame_Show("party1")
    t.Ready(B)
    t.Units(SWAPPED)
    t.world:Frames(3)
    t.inspect:Show()
    t.world:Frames(60)
    eq(at .. ", shown after somebody else's answer: without it", Shown(t), "//, no overlay, border, on party1")
    -- Blizzard itself shows the frame, but only after QUI heard of the answer.
    t = BlizzardInspectWorld(client)
    local listeners = t.world.listeners.INSPECT_READY
    check(at .. ", answered first: Blizzard is the other way round", listeners[1] == t.inspect and #listeners == 2)
    listeners[1], listeners[2] = listeners[2], listeners[1]
    t.Units(TOGETHER)
    Inspect(t, A, "party1")
    t.world:Frames(60)
    eq(at .. ", answered first: shown", Shown(t), ShownFor(A, "party1"))
    eq(at .. ", answered first: no update for the hidden frame", t.Updates(), "0 without title, 2 with")

    -- Both retries of a roster change are still to come when somebody else is inspected. The
    -- first one runs a frame after the search began, the last one 12 or 13 frames after it.
    local GONE = { party1 = B }
    for _, how in ipairs({ "the queue", "the event" }) do
        for _, case in ipairs({
            { "the next player", TOGETHER, "party1", GONE, B },
            { "the next player on the same unit", { focus = A, party2 = B }, "focus", { party2 = B }, B },
            { "the same player on another unit", TOGETHER, "party1", GONE, A },
        }) do
            local who = case[5]
            for _, retry in ipairs({ "first", "last" }) do
                local what = ("%s, %s after %s, the %s retry"):format(at, case[1], how, retry)
                t = Open(case[2], case[3])
                if how == "the queue" then Move(t, case[4]) end
                t.world:LeaveCombat()
                if how == "the queue" then t.world:Frame() else Move(t, case[4]) end
                check(what .. ": it is to come", not t.queue.IsPending(t.KEY) and #t.world.timers >= 2)
                if retry == "last" then t.world:Frames(2) end
                t.Units({ focus = who, target = who })
                t.env.InspectFrame_Show("focus")
                if retry == "last" then t.world:Frames(8) end
                t.Ready(who)
                t.Units({ focus = C, target = who })
                t.world:Frames(retry == "last" and 4 or 1)
                eq(what .. ": the frame stays with the focus", t.inspect.unit, "focus")
                t.Units({ focus = who, target = C })
                t.world:Fire("PLAYER_TARGET_CHANGED")
                check(what .. ": and stays open", t.inspect.shown)
                t.Ready(who)
                t.world:Frames(60)
                eq(what .. ": shown", Shown(t), ShownFor(who, "focus"))
                eq(what .. ": no errors", Errors(t), "")
            end
        end
    end
    -- The same if the frame is not closed in between, whoever tells QUI of the new player.
    for _, how in ipairs({ "an answer", "an update" }) do
        local what = ("%s, a new focus before the last retry, seen by %s"):format(at, how)
        t = Calm({ focus = A }, "focus")
        Move(t, { focus = A })
        t.world:Frame()
        t.Units({ focus = B, target = B })
        if how == "an answer" then t.Ready(B) else Update(t) end
        t.world:Frames(5)
        t.Units({ focus = C, target = B })
        t.world:Frames(30)
        eq(what .. ": the frame stays with the focus", t.inspect.unit, "focus")
        t.Ready(C)
        t.world:Frames(10)
        eq(what .. ": and shows the next one", Shown(t), ShownFor(C, "focus"))
    end
    -- The refresh still waits when the next player is answered for, with other tasks ahead of it
    -- or without. The roster did not move that one, so another focus after that does not either.
    -- Only Blizzard's title is left to do.
    local function NewFocus(what, combat, ahead)
        local w = Open({ focus = A }, "focus")
        for i = 1, ahead do
            w.queue.Enqueue("ahead" .. i, function() w.world.clock = w.world.clock + 2.01 end, "deferred")
        end
        Move(w, { focus = A })
        if not combat then w.world:LeaveCombat() end
        check(what .. ": the refresh waits", w.queue.IsPending(w.KEY) and w.inspect.header == "Anna")
        w.Units({ focus = B, target = B })
        w.Ready(B)
        return w
    end
    local function StaysOnFocus(w, what)
        eq(what .. ": the frame stays with the focus", w.inspect.unit, "focus")
        eq(what .. ": with the name of its player", w.inspect.header, "Bert")
        check(what .. ": all settled", not w.queue.IsPending(w.KEY) and #w.world.timers == 0)
        w.Units({ focus = C, target = A })
        w.world:Fire("PLAYER_TARGET_CHANGED")
        check(what .. ": and stays open", w.inspect.shown)
        w.Ready(C)
        w.world:Frames(10)
        eq(what .. ": and shows the next one", Shown(w), ShownFor(C, "focus"))
        eq(what .. ": no errors", Errors(w), "")
    end
    -- Forever's Blizzard does the title with every answer, Retail's only when the frame opens.
    local LATE = client == "Retail" and "Anna" or "Bert"
    for _, ahead in ipairs({ 0, 6 }) do
        for _, combat in ipairs({ false, true }) do
            local what = ("%s, a new focus %s the end of combat, behind %d"):format(at, combat and "before" or "after", ahead)
            for _, again in ipairs({ "after it", combat and "before it" or nil }) do
                t = NewFocus(what, combat, ahead)
                eq(what .. ": the title", t.inspect.header, combat and LATE or "Bert")
                if again == "before it" then t.Units({ focus = C, target = B }) end
                if combat then t.world:LeaveCombat() end
                t.Units({ focus = C, target = B })
                t.world:Frames(60)
                StaysOnFocus(t, what .. ", another one " .. again)
            end
            -- Without the last change the focus is shown.
            t = NewFocus(what, combat, ahead)
            if combat then t.world:LeaveCombat() end
            t.world:Frames(60)
            eq(what .. ": shown", Shown(t), ShownFor(B, "focus"))
            eq(what .. ": with the title", t.inspect.header, "Bert")
            -- The title was all that waited, so another answer finds nothing left to do.
            t.inspect.header = "Anna"
            t.Ready(B)
            eq(what .. ": which is done once", t.inspect.header, LATE)
        end
        -- The roster changes once more, now it may have moved the new player.
        local what = ("%s, a new focus, then the roster, behind %d"):format(at, ahead)
        t = NewFocus(what, true, ahead)
        Move(t, { focus = C, target = B })
        End(t)
        eq(what .. ": followed", t.inspect.unit, "target")
        eq(what .. ": with the title", t.inspect.header, "Bert")
        what = ("%s, a new focus, the roster right after the title, behind %d"):format(at, ahead)
        t = NewFocus(what, true, ahead)
        t.world:LeaveCombat()
        t.Units({ focus = C, target = B })
        while t.queue.IsPending(t.KEY) do t.world:Frame() end
        eq(what .. ": not moved before", t.inspect.unit, "focus")
        Move(t, { focus = C, target = B })
        t.world:Frames(60)
        eq(what .. ": followed", t.inspect.unit, "target")
    end
    -- The queue cannot read the new player. The retries still owe the title, also after the
    -- next pull, and still do not move the frame.
    for _, pulled in ipairs({ false, true }) do
        local what = at .. ", a new focus, unreadable after combat" .. (pulled and ", pulled again" or "")
        t = NewFocus(what, true, 0)
        t.world:LeaveCombat()
        t.Units({ focus = C, target = B })
        t.Secret(B)
        t.world:Frames(3)
        if pulled then
            t.world:Frame(function() Fight(t) end)
            t.world:Frames(12)
            check(what .. ": the title waits", t.queue.IsPending(t.KEY))
            t.world:LeaveCombat()
        end
        t.Secret(false)
        t.world:Frames(60)
        StaysOnFocus(t, what)
    end
    -- Without combat both retries do the title of whoever is inspected by then.
    for _, how in ipairs({ "an answer", "an update" }) do
        for _, frames in ipairs({ 0, 3 }) do
            t = Calm({ focus = A }, "focus")
            Move(t, { focus = A })
            t.world:Frames(frames)
            t.Units({ focus = B, target = B })
            if how == "an answer" then t.Ready(B) else Update(t) end
            t.world:Frames(20)
            eq(("%s, a new focus without combat, seen by %s after %d frames: with the title"):format(at, how, frames),
                t.inspect.header .. " on " .. t.inspect.unit, "Bert on focus")
        end
    end
    -- The answer is for the player the refresh looks for, or the first to name one. Neither ends it.
    for _, named in ipairs({ true, false }) do
        for _, combat in ipairs({ true, false }) do
            local what = ("%s, the refresh waits, the answer %s, %s"):format(at,
                named and "is for the same player" or "names the player", combat and "in combat" or "after it")
            if named then
                t = Open()
            else
                t = BlizzardInspectWorld(client)
                t.Units(TOGETHER)
                t.world.combat = true
                t.env.InspectFrame_Show("party1")
                t.Secret(true)
                t.inspect:Show()
            end
            Move(t, TOGETHER)
            t.Secret(false)
            if not combat then t.world:LeaveCombat() end
            t.Ready(A)
            check(what .. ": it still does", t.queue.IsPending(t.KEY))
            t.Units(SWAPPED)
            if combat then t.world:LeaveCombat() end
            t.world:Frames(60)
            eq(what .. ": followed", t.inspect.unit, "party2")
            eq(what .. ": no errors", Errors(t), "")
        end
    end
    -- Another answer for the same player, or the first time they can be read, ends nothing.
    -- The units may still change after the event.
    for _, retry in ipairs({ "first", "last" }) do
        t = Calm()
        Move(t, TOGETHER)
        if retry == "last" then t.world:Frame() end
        t.Ready(A)
        if retry == "last" then t.world:Frames(10) end -- the update for it still needs the unit
        t.Units(SWAPPED)
        t.world:Frames(retry == "last" and 2 or 1)
        eq(("%s, answered again before the %s retry: followed"):format(at, retry), t.inspect.unit, "party2")
        t.world:Frames(60)
        eq(("%s, answered again before the %s retry: shown"):format(at, retry), Shown(t), ShownFor(A, "party2"))
    end
    for _, answered in ipairs({ false, true }) do
        local what = at .. ", found by the first retry, moved again before the last"
            .. (answered and ", answered in between" or "")
        t = Calm()
        Move(t, TOGETHER)
        t.Units(SWAPPED)
        t.world:Frame()
        eq(what .. ": it was", t.inspect.unit, "party2")
        if answered then t.Ready(A) end
        t.world:Frames(10)
        t.Units({ party1 = B, party3 = A })
        t.world:Frames(2)
        eq(what .. ": followed", t.inspect.unit, "party3")
        t.world:Frames(60)
        eq(what .. ": shown", Shown(t), ShownFor(A, "party3"))
    end
    t = BlizzardInspectWorld(client)
    t.Units(TOGETHER)
    t.env.InspectFrame_Show("party1")
    t.Secret(true)
    t.inspect:Show()
    Move(t, TOGETHER)
    t.world:Frame()
    t.Secret(false)
    Update(t)
    t.Units(SWAPPED)
    t.world:Frames(12)
    eq(at .. ", first read before the last retry: followed", t.inspect.unit, "party2")
    t.Ready(A)
    t.world:Frames(10)
    eq(at .. ", first read before the last retry: shown with the answer", Shown(t), ShownFor(A, "party2"))
    -- While the whole interface is hidden nobody is inspected, but IsShown stays true.
    t = Calm()
    Move(t, { party1 = B, target = B })
    t.inspect:OnHide()
    t.inspect:Run("OnHide")
    t.world:Frames(30)
    eq(at .. ", interface hidden before the retries: the frame gets no unit", t.inspect.unit, nil)

    -- The player is away when the roster changes, and the next pull comes before a retry finds
    -- them as the target, the focus or under the mouse. Until combat ends they are back in the
    -- group, and again under that unit when the queue looks for them.
    for _, alias in ipairs({ "target", "focus", "mouseover" }) do
        for _, raid in ipairs({ false, true }) do
            for _, retry in ipairs({ "first", "last" }) do
                local first, second = raid and "raid1" or "party1", raid and "raid2" or "party2"
                local function Point(player, away)
                    t.Units({ [first] = B, [second] = not away and A or nil, [alias] = player })
                    if alias == "target" then t.world:Fire("PLAYER_TARGET_CHANGED") end
                end
                local what = ("%s, %s found by the %s retry in combat, in %s"):format(at, alias, retry,
                    raid and "raid" or "party")
                t = Calm({ [first] = A, [second] = B }, first)
                Move(t, { [first] = B })
                if retry == "last" then t.world:Frames(3) end
                Fight(t)
                Point(A, true)
                t.world:Frames(retry == "last" and 10 or 1)
                check(what .. ": the refresh waits", t.queue.IsPending(t.KEY) and t.inspect.unit == first)
                eq(what .. ": and nothing else searches", Local(t.inspect.hooks.OnShow[1], "inspectRosterRetry"), nil)
                Point(nil)
                -- For the first one before the last would find the group unit.
                t.world:Frames(retry == "last" and 20 or 3)
                t.world:LeaveCombat()
                Point(A)
                t.world:Frame()
                eq(what .. ": the group unit", t.inspect.unit, second)
                Point(alias ~= "mouseover" and C or nil)
                check(what .. ": the frame stays open", t.inspect.shown)
                Update(t)
                t.world:Frames(60)
                eq(what .. ": still shown", Shown(t), ShownFor(A, second))
                eq(what .. ": no errors", Errors(t), "")
            end
        end
    end

    -- The roster changes again while the retries of the last change are still to come. They would
    -- look for whoever is inspected by now, before the newer change is settled.
    local function OpenCalm(units, unit)
        local w = BlizzardInspectWorld(client)
        w.Units(units)
        Inspect(w, A, unit)
        w.world:Frames(60)
        return w
    end
    t = OpenCalm({ focus = A }, "focus")
    Move(t, { focus = A })
    t.world:Frames(2)
    t.Units({ focus = B, target = B })
    t.Ready(B)
    t.world:Frames(3)
    t.world:Fire("GROUP_ROSTER_UPDATE")
    t.world:Frames(6)
    t.Units({ focus = C, target = B })
    t.world:Frames(2)
    eq(at .. ", changed again without combat: not moved by the older retry", t.inspect.unit, "focus")
    t.Units({ focus = C, target = B, party2 = B })
    t.world:Frames(60)
    eq(at .. ", changed again without combat: followed", t.inspect.unit, "party2")
    t.Units({ focus = C, target = A, party2 = B })
    t.world:Fire("PLAYER_TARGET_CHANGED")
    check(at .. ", changed again without combat: open with the next target", t.inspect.shown)
    eq(at .. ", changed again without combat: shown", Shown(t), ShownFor(B, "party2"))
    eq(at .. ", changed again without combat: no errors", Errors(t), "")
    -- The newer change comes in combat and waits behind other tasks after it. The units change
    -- after the event, so the older retry finds the player too early to end the wait.
    for _, retry in ipairs({ "first", "last" }) do
        local what = ("%s, changed again in combat, the older %s retry"):format(at, retry)
        t = OpenCalm(TOGETHER, "party1")
        Move(t, TOGETHER)
        if retry == "last" then t.world:Frames(2) end
        Fight(t)
        for i = 1, 14 do
            t.queue.Enqueue("ahead" .. i, function() t.world.clock = t.world.clock + 2.01 end, "deferred")
        end
        Move(t, TOGETHER)
        t.world.combat = false
        t.world:Fire(REGEN)
        t.world:Frames(retry == "last" and 11 or 1)
        check(what .. ": the refresh still waits", t.queue.IsPending(t.KEY))
        if retry == "first" then t.world:Frames(12) end
        t.Units(SWAPPED)
        t.world:Frames(60)
        eq(what .. ": followed", Shown(t), ShownFor(A, "party2"))
        check(what .. ": all settled", not t.queue.IsPending(t.KEY) and #t.world.timers == 0)
        eq(what .. ": no errors", Errors(t), "")
    end

    -- Addons cannot read the next focus while Blizzard fills the frame for them, before or after
    -- the end of combat. The refresh must not go back to the player it waited for.
    local OLD_FOCUS = { focus = A, target = A, party1 = C, party2 = B }
    local NEW_FOCUS = { focus = B, target = A, party1 = C, party2 = B }
    for _, combat in ipairs({ false, true }) do
        for _, who in ipairs({ true, B }) do
            for _, early in ipairs({ false, true }) do
                for _, frames in ipairs({ 1, 5, 30 }) do
                    for _, other in ipairs({ false, C }) do
                        local what = ("%s, a new focus %s combat, %s, %s, for %d frames%s"):format(at,
                            combat and "in" or "after", who == B and "unreadable" or "all unreadable", Order(early),
                            frames, other and ", then somebody else's answer" or "")
                        t = Open(OLD_FOCUS, "focus")
                        t.Order(early)
                        Move(t, OLD_FOCUS)
                        if not combat then t.world:LeaveCombat() end
                        t.Units(NEW_FOCUS)
                        t.Secret(who)
                        t.Ready(B)
                        if other then t.Ready(other) end
                        if combat then t.world:LeaveCombat() end
                        t.world:Frames(frames)
                        eq(what .. ": the frame stays with the focus", t.inspect.unit, "focus")
                        t.Secret(false)
                        if frames > 12 then Update(t) end -- after the last retry
                        t.world:Frames(60)
                        eq(what .. ": shown", Shown(t), ShownFor(B, "focus"))
                        if frames < 12 then eq(what .. ": with the title", t.inspect.header, "Bert") end
                        t.Units({ focus = B, target = C, party1 = C, party2 = B })
                        t.world:Fire("PLAYER_TARGET_CHANGED")
                        check(what .. ": open with the next target", t.inspect.shown)
                        check(what .. ": all settled", not t.queue.IsPending(t.KEY) and #t.world.timers == 0)
                        eq(what .. ": no errors", Errors(t), "")
                    end
                end
            end
        end
    end
    -- From then on the roster may move that player as well.
    for _, early in ipairs({ false, true }) do
        local what = ("%s, a new player on the unit, unreadable, %s"):format(at, Order(early))
        t = Open()
        t.Order(early)
        Move(t, SWAPPED)
        t.Secret(true)
        t.Ready(B)
        Move(t, { party1 = C, party2 = A, party3 = B })
        t.Secret(false)
        eq(what .. ": followed", End(t), ShownFor(B, "party3"))
        eq(what .. ": with the title", t.inspect.header, "Bert")
        eq(what .. ": no errors", Errors(t), "")
    end
    -- An answer that Blizzard did not take was for a tooltip or another addon. It names nobody,
    -- wherever its player is when the units can be read again. Neither does another one for the
    -- same player. By whether anybody can be read, who is where, whose answer it is, who is
    -- where after it, and whether the roster event comes before the answer.
    for _, case in ipairs({
        { "for the next one on the unit, readable", false, TOGETHER, B, SWAPPED },
        { "for the next one on the unit", true, TOGETHER, B, SWAPPED },
        { "for the next one on the unit, who moves after the event", true, TOGETHER, B, SWAPPED, true },
        { "for the player, who moves after the event", true, TOGETHER, A, SWAPPED, true },
        { "for somebody else on the target", true, WITH_TARGET, C, WITH_TARGET_SWAPPED },
        { "for somebody else after the change", true, WITH_TARGET_SWAPPED, C, WITH_TARGET_SWAPPED },
        { "for somebody else after the change, readable", false, WITH_TARGET_SWAPPED, C, WITH_TARGET_SWAPPED },
    }) do
        for _, combat in ipairs({ true, false }) do
            for _, early in ipairs({ false, true }) do
                local what = ("%s, an answer %s, %s, %s"):format(at, case[1], combat and "in combat" or "after it",
                    Order(early))
                t = Open()
                t.Order(early)
                if case[6] or case[3] == case[5] then Move(t, case[3]) else t.Units(case[3]) end
                if not combat then t.world:LeaveCombat() end
                t.Secret(case[2])
                t.Ready(case[4])
                if case[6] then t.Units(case[5]) else Move(t, case[5]) end
                t.Secret(false)
                if combat then t.world:LeaveCombat() end
                t.world:Frames(60)
                eq(what .. ": followed", t.inspect.unit, "party2")
                eq(what .. ": with the title", t.inspect.header, "Anna")
                t.Ready(A)
                t.world:Frames(10)
                eq(what .. ": and shown with the next answer", Shown(t), ShownFor(A, "party2"))
                eq(what .. ": no errors", Errors(t), "")
            end
        end
    end
    -- Nor does whatever else Blizzard's frame hears of. The first answer after it is still the
    -- one that names the player, who moves after the event.
    for _, event in ipairs({ { "UNIT_NAME_UPDATE", "party1" }, { "INSPECT_READY", SECRET } }) do
        t = OpenSecret()
        Move(t, TOGETHER)
        t.world:Fire(event[1], event[2])
        t.Ready(A)
        t.Units(SWAPPED)
        t.Secret(false)
        End(t)
        eq(("%s, never read, %s before the answer: followed"):format(at, event[1]), t.inspect.unit, "party2")
    end
    -- The roster did not move a new focus that addons could not read, so another one does not
    -- move the frame either.
    for _, combat in ipairs({ false, true }) do
        local what = ("%s, a new focus, unreadable, and another one %s combat"):format(at, combat and "in" or "after")
        t = Open({ focus = A }, "focus")
        Move(t, { focus = A })
        if not combat then t.world:LeaveCombat() end
        t.Units({ focus = B, target = B })
        t.Secret(true)
        t.Ready(B)
        t.Secret(false)
        t.Units({ focus = C, target = B })
        if combat then t.world:LeaveCombat() end
        t.world:Frames(60)
        StaysOnFocus(t, what)
    end
    -- The refresh found the last player on the target, but the frame stayed with the focus. The
    -- next one there, unreadable again, is looked for from the focus, not from the target.
    t = NewFocus(at .. ", two new focuses", true, 0)
    t.world:LeaveCombat()
    t.Units({ focus = C, target = B })
    while t.queue.IsPending(t.KEY) do t.world:Frame() end
    t.Secret(true)
    t.Ready(C)
    t.Secret(false)
    Move(t, { focus = A, target = C, party2 = C })
    t.world:Frames(60)
    eq(at .. ", two new focuses, the second unreadable: followed to the group unit", Shown(t), ShownFor(C, "party2"))
    -- What addons can read still counts once.
    t = OpenCalm({ focus = A }, "focus")
    t.Units({ focus = B })
    t.Ready(B)
    Update(t)
    eq(at .. ", a new focus: shown", t.Texts(), TitleOf(B))
    for _, player in ipairs({ C, B }) do
        t.Units({ focus = player })
        Update(t)
    end
    eq(at .. ", a new focus and back: not shown again without another answer", t.Texts(), EMPTY_TITLE)

    -- An answer that Blizzard took for a player addons cannot read yet counts like any other:
    -- once, and only while the unit is theirs. So each case has to end the same way for a player
    -- who can be read all the time.
    local NOBODY = "//no overlay, border"
    local function ShownNow(w) return w.Texts() .. w.Slot() end
    local function Focus(w, player)
        w.Units({ focus = player })
        Update(w)
    end
    -- The search for the player is over, and combat before it.
    local function Settle(w)
        if w.world.combat then w.world:LeaveCombat() end
        w.world:Frames(20)
        assert(not w.queue.IsPending(w.KEY) and #w.world.timers == 0)
    end
    for _, player in ipairs({ B, A }) do
        local other = player == A and B or A
        for _, who in ipairs({ false, player, true }) do
            for _, combat in ipairs({ true, false }) do
                for _, early in ipairs({ false, true }) do
                    local at = ("%s, %s %s, answered %s combat, %s"):format(at, player.name, -- luacheck: ignore 431
                        who == true and "and all unreadable" or who and "unreadable" or "readable",
                        combat and "in" or "after", Order(early))
                    -- Anna is on the focus when the roster changes, then `player` is and is answered for.
                    local function Answered()
                        t = Open({ focus = A }, "focus")
                        t.Order(early)
                        Move(t, { focus = A })
                        if not combat then t.world:LeaveCombat() end
                        t.Units({ focus = player })
                        t.Secret(who)
                        t.Ready(player)
                    end

                    Answered()
                    t.Secret(false)
                    Settle(t)
                    Update(t)
                    eq(at .. ": shown", Shown(t), ShownFor(player, "focus"))
                    Focus(t, C)
                    eq(at .. ": nobody on the next focus", ShownNow(t), NOBODY)
                    Focus(t, player)
                    eq(at .. ": not shown again", ShownNow(t), NOBODY)
                    t.Ready(player)
                    t.world:Frames(10)
                    eq(at .. ": but with another answer", Shown(t), ShownFor(player, "focus"))
                    eq(at .. ": no errors", Errors(t), "")

                    -- Somebody else gets the focus before addons could read the player, and may be
                    -- unreadable at first as well.
                    Answered()
                    Settle(t)
                    Focus(t, C)
                    t.Secret(false)
                    Update(t)
                    eq(at .. ", then gone: nobody on the next focus", ShownNow(t), NOBODY)
                    Focus(t, player)
                    eq(at .. ", then gone: nobody afterwards", ShownNow(t), NOBODY)
                    Answered()
                    Settle(t)
                    t.Secret(false)
                    Focus(t, other)
                    eq(at .. ", then gone: nor anybody shown before", ShownNow(t), NOBODY)

                    -- A tooltip asks for the player while somebody else has the focus. That answer
                    -- is still to be used, unless there is yet another one.
                    for _, updated in ipairs({ true, false }) do
                        for _, last in ipairs({ player, other }) do
                            local what = ("%s, then gone, answered again %s, the last one for %s"):format(at,
                                updated and "after an update" or "at once", last.name)
                            Answered()
                            Settle(t)
                            t.Units({ focus = C })
                            if updated then Update(t) end
                            t.Ready(player)
                            if last ~= player then t.Ready(last) end
                            t.Secret(false)
                            if last == player then Update(t) end
                            Focus(t, player)
                            eq(what, ShownNow(t), last == player and TitleOf(player) .. SlotOf(player) or NOBODY)
                        end
                    end

                    -- Nobody asks for an update but the answer itself.
                    Answered()
                    Settle(t)
                    t.Secret(false)
                    t.Ready(player)
                    t.world:Frames(10)
                    eq(at .. ", answered again when readable: shown", Shown(t), ShownFor(player, "focus"))

                    -- What QUI hears after the last retry does not make the player unknown, nor do
                    -- the answers for others.
                    for _, late in ipairs({ "an answer", "an update" }) do
                        Answered()
                        if late == "an update" then t.Ready(C) end
                        if combat then t.world:LeaveCombat() end
                        t.world:Frames(17)
                        if late == "an answer" then t.Ready(C) else Update(t) end
                        t.world:Frames(13)
                        t.Secret(false)
                        Update(t)
                        eq(("%s, %s after the last retry: shown"):format(at, late), Shown(t), ShownFor(player, "focus"))
                        eq(("%s, %s after the last retry: no errors"):format(at, late), Errors(t), "")
                    end

                    -- The next session knows nothing of it.
                    Answered()
                    Settle(t)
                    t.inspect:OnHide()
                    t.inspect:Run("OnHide")
                    t.Units({ target = player })
                    t.Secret(false)
                    Update(t)
                    eq(at .. ", hidden: not shown for the target", ShownNow(t), NOBODY)
                end
            end
        end
    end
    -- The same if the player could not be read since the frame opened, on a unit of the group.
    for _, who in ipairs({ A, true }) do
        for _, early in ipairs({ false, true }) do
            for _, late in ipairs({ "an answer", "an update" }) do
                local what = ("%s, never read, %s, %s, %s after 17 frames"):format(at,
                    who == A and "unreadable" or "all unreadable", Order(early), late)
                t = Unread(TOGETHER, who, early)
                if late == "an update" then t.Ready(C) end
                t.world:Frames(17)
                if late == "an answer" then t.Ready(C) else Update(t) end
                t.world:Frames(13)
                t.Secret(false)
                Update(t)
                eq(what .. ": shown", Shown(t), ShownFor(A, "party1"))
                for _, player in ipairs({ B, A }) do
                    t.Units({ party1 = player })
                    Update(t)
                    eq(what .. ": nobody for " .. player.name .. " after that", ShownNow(t), NOBODY)
                end
                eq(what .. ": no errors", Errors(t), "")
            end
        end
    end
    -- Another answer for the player who is shown helps if they could not be read in between, but
    -- only once, and whoever else is answered for. One that Blizzard took in the meantime is used
    -- up when they are shown with it.
    for _, early in ipairs({ false, true }) do
        local what = ("%s, answered again while shown, %s"):format(at, Order(early))
        local function ReadAgain()
            t.Secret(true)
            Update(t)
            local before = ShownNow(t)
            t.Secret(false)
            Update(t)
            return before .. " > " .. ShownNow(t)
        end
        t = OpenCalm({ focus = A }, "focus")
        t.Order(early)
        t.Ready(A)
        t.Ready(C)
        eq(what .. ": back once readable", ReadAgain(), NOBODY .. " > " .. TitleOf(A) .. SlotOf(A))
        eq(what .. ": not a second time", ReadAgain(), NOBODY .. " > " .. NOBODY)
        t.Secret(true)
        t.Ready(A)
        t.Secret(false)
        Update(t)
        eq(what .. ": with the next one", Shown(t), ShownFor(A, "focus"))
        eq(what .. ": which is used up", ReadAgain(), NOBODY .. " > " .. NOBODY)
        t.Units({ focus = B })
        t.Secret(true)
        t.Ready(B)
        t.Secret(false)
        t.Ready(B)
        eq(what .. ": two for the next player", ReadAgain(), NOBODY .. " > " .. TitleOf(B) .. SlotOf(B))
        eq(what .. ": and not three", ReadAgain(), NOBODY .. " > " .. NOBODY)
        eq(what .. ": no errors", Errors(t), "")
    end
    -- Nobody finds Anna after the roster change, and Bert, who has the focus instead, cannot be
    -- read when Blizzard takes his answer. That does not end the search: if the next pull comes
    -- before the last retry, the queue takes over and does Blizzard's title after combat.
    for _, who in ipairs({ B, true }) do
        for _, early in ipairs({ false, true }) do
            local what = ("%s, a new focus, %s, pulled before the last retry, %s"):format(at,
                who == B and "unreadable" or "all unreadable", Order(early))
            t = Calm({ focus = A }, "focus")
            t.Order(early)
            t.Secret(who)
            Move(t, { focus = B })
            t.world:Frames(2)
            t.Ready(B)
            t.world:Frame(function() Fight(t) end)
            t.world:Frames(12)
            check(what .. ": the refresh waits", t.queue.IsPending(t.KEY) and #t.world.timers == 0)
            t.Secret(false)
            eq(what .. ": shown", End(t), ShownFor(B, "focus"))
            eq(what .. ": with the title", t.inspect.header, "Bert")
            eq(what .. ": no errors", Errors(t), "")
        end
    end
    -- Bert gets Anna's unit and is answered for while addons cannot read them. The next roster
    -- change puts them back, but the search for them waits. It has their answer already: neither
    -- another one, which Blizzard does not take now, nor one for somebody else undoes that.
    for _, search in ipairs({ "in combat", "without combat", "after the first retry" }) do
        for _, who in ipairs({ B, true }) do
            for _, early in ipairs({ false, true }) do
                local what = ("%s, answered for, %s, then swapped back %s, %s"):format(at,
                    who == B and "unreadable" or "all unreadable", search, Order(early))
                t = search == "in combat" and Open() or Calm()
                t.Order(early)
                t.Secret(who)
                -- Without combat Anna is away, or Inspect goes with them if they can be read.
                Move(t, search ~= "in combat" and who == B and { party1 = B } or SWAPPED)
                t.Ready(B)
                Move(t, TOGETHER)
                if search == "after the first retry" then t.world:Frames(2) end
                check(what .. ": the search is still to come", search == "in combat" == t.queue.IsPending(t.KEY)
                    and (search == "in combat" or Local(t.inspect.hooks.OnShow[1], "inspectRosterRetry") ~= nil))
                t.Ready(B)
                t.Ready(C)
                t.Secret(false)
                if search == "in combat" then t.world:LeaveCombat() end
                t.world:Frames(60)
                eq(what .. ": followed and shown", Shown(t), ShownFor(B, "party2"))
                eq(what .. ": with the title", t.inspect.header, "Bert")
                for _, units in ipairs({ SWAPPED, TOGETHER }) do
                    t.Units(units)
                    Update(t)
                end
                eq(what .. ": but only once", ShownNow(t), NOBODY)
                check(what .. ": all settled", not t.queue.IsPending(t.KEY) and #t.world.timers == 0)
                eq(what .. ": no errors", Errors(t), "")
            end
        end
    end
    for _, early in ipairs({ false, true }) do
        -- The roster did not move a new focus, so the search is not for them. Once they are gone,
        -- another answer for them waits like any other.
        local what = ("%s, a new focus, unreadable, gone before the search, %s"):format(at, Order(early))
        t = Open({ focus = A }, "focus")
        t.Order(early)
        Move(t, { focus = A })
        t.Units({ focus = B })
        t.Secret(true)
        t.Ready(B)
        t.Units({ focus = C })
        t.Ready(B)
        t.Secret(false)
        Settle(t)
        Update(t)
        eq(what .. ": nobody on the next focus", ShownNow(t), NOBODY)
        Focus(t, B)
        eq(what .. ": shown when back", Shown(t), ShownFor(B, "focus"))
        eq(what .. ": no errors", Errors(t), "")

        -- One more answer during the search does not use up the one that came before it.
        what = ("%s, answered again while shown and in the search, %s"):format(at, Order(early))
        t = Open()
        t.Order(early)
        t.Ready(A)
        t.Secret(true)
        Move(t, SWAPPED)
        t.Ready(A)
        t.Secret(false)
        eq(what .. ": followed", End(t), ShownFor(A, "party2"))
        for _, again in ipairs({ true, false }) do
            t.Secret(true)
            Update(t)
            eq(what .. ": nobody while unreadable", ShownNow(t), NOBODY)
            t.Secret(false)
            Update(t)
            eq(what .. (again and ": back once readable" or ": not a second time"), ShownNow(t),
                again and TitleOf(A) .. SlotOf(A) or NOBODY)
        end

        -- Bert's answer waits for addons to read them when Carl is answered for and then gets the
        -- focus. Carl's answer counts, whatever is left of the other one.
        what = ("%s, a new focus, unreadable, then another one, %s"):format(at, Order(early))
        t = OpenCalm({ focus = A }, "focus")
        t.Order(early)
        t.Units({ focus = B })
        t.Secret(true)
        t.Ready(B)
        t.Ready(C)
        t.Units({ focus = C })
        t.Secret(false)
        Update(t)
        eq(what .. ": shown", Shown(t), ShownFor(C, "focus"))
        eq(what .. ": no errors", Errors(t), "")
    end
    -- Bert was answered for twice, then the focus is empty for a moment. Another answer in that
    -- moment shows them again, but only once, whoever hears of it first. The redraws are QUI's
    -- own, or the ones the character pane asks for with every answer.
    for _, pane in ipairs({ false, true }) do
        local logs = {}
        for _, early in ipairs({ false, true }) do
            local what = ("%s, focus lost twice, %s, %s"):format(at,
                pane and "with the character pane's events" or "updated", Order(early))
            t = BlizzardInspectWorld(client)
            if pane then Local(t.env.QUI_RefreshCharacterPane, "RegisterCharacterPaneEvents")() end
            t.Order(early)
            t.Units({ focus = B })
            Inspect(t, B, "focus")
            t.world:Frames(60)
            t.Ready(B)
            t.world:Frames(10)
            eq(what .. ": shown", Shown(t), ShownFor(B, "focus"))
            t.Units({})
            t.Ready(B)
            t.world:Frame()
            t.Units({ focus = B })
            if pane then t.world:Frames(5) else Update(t) end
            local log = { Shown(t) }
            for _, player in ipairs({ false, B }) do
                Focus(t, player or nil)
                log[#log + 1] = ShownNow(t)
            end
            logs[early] = table.concat(log, " > ")
            eq(what .. ": back once", logs[early], ShownFor(B, "focus") .. " > " .. NOBODY .. " > " .. NOBODY)
            eq(what .. ": no errors", Errors(t), "")
        end
        eq(("%s, focus lost twice, %s: the same in either order"):format(at, pane and "with the pane" or "updated"),
            logs[true], logs[false])
    end

    -- Who is shown after an update, and after another one with each of `players` on the focus.
    local function Seen(w, players)
        local log = {}
        for i = 0, #players do
            if i > 0 then w.Units({ focus = players[i] or nil }) end
            Update(w)
            local now = ShownNow(w)
            for _, player in ipairs({ A, B, C }) do
                if now == TitleOf(player) .. SlotOf(player) then now = player.name end
            end
            log[#log + 1] = now == NOBODY and "nobody" or now
        end
        return table.concat(log, " > ")
    end
    for _, combat in ipairs({ true, false }) do
        for _, early in ipairs({ false, true }) do
            local at = ("%s, %s, %s"):format(at, combat and "in combat" or "without combat", Order(early)) -- luacheck: ignore 431
            local function OpenFocus()
                t = OpenCalm({ focus = A }, "focus")
                t.Order(early)
                if combat then Fight(t) end
            end

            -- Anna is answered for once more while the search for them has their answer already, and
            -- does not find them. They were not shown with either, so the next time they get the
            -- focus they are, but only once.
            for _, who in ipairs({ true, false }) do
                for _, gone in ipairs({ "somebody else", "nobody" }) do
                    local what = ("%s, answered again in the search, %s, %s has the focus"):format(at,
                        who and "all unreadable" or "readable", gone)
                    OpenFocus()
                    t.Secret(who)
                    t.Ready(A)
                    if not who then t.Units({}) end
                    t.world:Fire("GROUP_ROSTER_UPDATE")
                    t.Units({ focus = gone == "somebody else" and C or nil })
                    t.Ready(A)
                    t.Secret(false)
                    Settle(t)
                    t.Units({ focus = C })
                    eq(what .. ": shown once when back", Seen(t, { A, false, A }), "nobody > Anna > nobody > nobody")
                    eq(what .. ": no errors", Errors(t), "")
                end
            end

            -- Bert is answered for, then the search for them goes on while Anna has the focus. The
            -- next answers are for Carl and Bert. The last one replaces Carl's, and both of Bert's
            -- count as one, whoever could be read.
            for _, who in ipairs({ true, B, false }) do
                local at = ("%s, answered for in the search after somebody else, %s"):format(at, -- luacheck: ignore 431
                    who == true and "all unreadable" or who and "unreadable" or "readable")
                for _, case in ipairs({
                    { "the next focus", { C, B }, "Bert > nobody > nobody" },
                    { "focus lost", { false, B, false, B }, "Bert > nobody > nobody > nobody > nobody" },
                }) do
                    OpenFocus()
                    t.Units({ focus = B })
                    t.Secret(who)
                    t.Ready(B)
                    Move(t, { focus = A })
                    t.Ready(C)
                    t.Ready(B)
                    t.Units({ focus = B })
                    t.Secret(false)
                    Settle(t)
                    eq(("%s, %s: shown once"):format(at, case[1]), Seen(t, case[2]), case[3])
                    eq(("%s, %s: no errors"):format(at, case[1]), Errors(t), "")
                end
            end

            -- While the frame was hidden there was an answer for Bert, but not for the inspection
            -- that opens it. It must not count on top of the one that does. By who had the focus
            -- then (nil: QUI was not loaded), and whether the inspection starts after it.
            for _, case in ipairs({
                { "before QUI loaded", nil, true },
                { "while waiting for Anna", A, true },
                { "without a focus", false, true },
                { "while waiting for Anna, then gets their focus", A, false },
                { "without a focus, then gets it", false, false },
            }) do
                for _, other in ipairs({ C, false }) do
                    local what = ("%s, answered for %s%s"):format(at, case[1], other and ", then somebody else" or "")
                    t = BlizzardInspectWorld(client, function(_, frame)
                        if case[2] == nil then frame.world.ns._lastInspectReadyGUID = B.guid end
                    end)
                    t.Order(early)
                    if case[2] ~= nil then
                        t.Units({ focus = case[2] or nil })
                        t.env.InspectFrame_Show("focus")
                        t.Secret(A)
                        t.Ready(B)
                        t.Secret(false)
                    end
                    check(what .. ": does not open the frame", not t.inspect.shown)
                    t.Units({ focus = B })
                    if case[3] then t.env.InspectFrame_Show("focus") end
                    if combat then Fight(t) end
                    t.Ready(B)
                    if other then t.Ready(other) end
                    End(t)
                    eq(what .. ": shown once", Seen(t, { false, B, false, B }), "Bert > nobody > nobody > nobody > nobody")
                    eq(what .. ": no errors", Errors(t), "")
                end
            end

            -- The roster did not move Bert, who got the focus and lost it again, so the search is not
            -- for them. An answer for Anna replaces the last one for Bert as usual.
            for _, who in ipairs({ true, B }) do
                local what = ("%s, a new focus, %s, gone, then answered for the last one"):format(at,
                    who == B and "unreadable" or "all unreadable")
                OpenFocus()
                Move(t, { focus = A })
                t.Units({ focus = B })
                t.Secret(who)
                t.Ready(B)
                t.Units({ focus = C })
                t.Ready(B)
                t.Ready(A)
                t.Units({ focus = B })
                t.Secret(false)
                Settle(t)
                eq(what .. ": nobody when back", Seen(t, { false, B }), "nobody > nobody > nobody")
                eq(what .. ": no errors", Errors(t), "")
            end

            -- Something else shows the frame before there is an answer, and its player cannot be read
            -- or the unit is empty. The first answer after that names them and counts once as well.
            for _, how in ipairs({ "unreadable", "empty" }) do
                local what = ("%s, shown before the first answer, %s"):format(at, how)
                t = BlizzardInspectWorld(client)
                t.Order(early)
                t.Units({ focus = how == "unreadable" and A or nil })
                t.env.InspectFrame_Show("focus")
                t.Secret(how == "unreadable")
                t.inspect:Show()
                t.Secret(false)
                t.Units({ focus = A })
                if combat then Fight(t) end
                t.Ready(A)
                End(t)
                eq(what .. ": shown once", Seen(t, { false, A, false, A }), "Anna > nobody > nobody > nobody > nobody")
                eq(what .. ": no errors", Errors(t), "")
            end
        end
    end
    -- An older answer does not count for a new inspection either if something else shows the frame
    -- before its own answer: one that came while Blizzard's frame did not listen, or before QUI
    -- loaded. If the frame was shown by then, it does, but once.
    t = BlizzardInspectWorld(client)
    t.inspect:UnregisterEvent("INSPECT_READY")
    t.Units({ focus = A })
    t.env.InspectFrame_Show("focus")
    t.Secret(A)
    t.Ready(B)
    t.Secret(false)
    t.Units({ focus = B })
    t.env.InspectFrame_Show("focus")
    t.inspect:Show()
    t.world:Frames(60)
    eq(at .. ", an older answer, then a new inspection: nobody", Seen(t, {}), "nobody")
    t.Ready(B)
    eq(at .. ", an older answer, then a new inspection: shown with its own", Seen(t, { false, B }), "Bert > nobody > nobody")
    -- Not even for the same inspection if it was for somebody else, who has the focus by now.
    t = BlizzardInspectWorld(client)
    t.inspect:UnregisterEvent("INSPECT_READY")
    t.Units({ focus = A })
    t.env.InspectFrame_Show("focus")
    t.Ready(B)
    t.Units({ focus = B })
    t.inspect:Show()
    t.world:Frames(60)
    eq(at .. ", an older answer for somebody else, who gets the focus: nobody", Seen(t, {}), "nobody")
    -- The skin may be turned on later, with the frame shown and answered for. QUI knows that
    -- answer already, so there is nothing to replay and no update for it. Without the frame there
    -- is nothing to do at all.
    t = BlizzardInspectWorld(client, function(env, frame)
        local ns, general = frame.world.ns, {}
        ns.Addon.db = { profile = { general = general } }
        local OnAddOnLoaded = ns.SkinBase.OnAddOnLoaded
        ns.SkinBase.OnAddOnLoaded = function(_, callback)
            ns.SkinBase.OnAddOnLoaded = OnAddOnLoaded -- frames/inspect.lua comes next
            env.InspectFrame = nil
            eq(at .. ", loaded without the frame: not done", callback(), false)
            env.InspectFrame, general.skinInspectFrame = frame, false
            eq(at .. ", loaded without the skin: not done", callback(), false)
            env.InspectFrame_Show("target")
            frame:Show()
            for _, player in ipairs({ A, C }) do
                ns._lastInspectReadyGUID = player.guid
                frame.world:Fire("INSPECT_READY", player.guid)
            end
            frame.world:Frames(60)
            general.skinInspectFrame = nil
            callback()
        end
    end)
    t.world:Frames(5)
    eq(at .. ", skinned while shown: nothing to replay", t.Updates(), "0 without title, 0 with")
    t.world:Frames(60)
    eq(at .. ", skinned while shown: still there", Shown(t), ShownFor(A, "target"))
    eq(at .. ", skinned while shown: no errors", Errors(t), "")
    for _, shown in ipairs({ true, false }) do
        local what = ("%s, answered before QUI loaded, %s"):format(at, shown and "shown" or "still hidden")
        t = BlizzardInspectWorld(client, function(env, frame)
            frame.world.ns._lastInspectReadyGUID = A.guid
            env.InspectFrame_Show("target")
            if shown then frame:Show() end
        end)
        if not shown then t.inspect:Show() end
        t.world:Frames(60)
        for _, answered in ipairs({ false, true }) do
            if answered then t.Ready(A) end
            local log = {}
            for i, player in ipairs({ A, false, A }) do
                if i > 1 then t.Target(player or nil) end
                Update(t)
                log[i] = ShownNow(t) == NOBODY and "nobody" or Shown(t)
            end
            eq(what .. (answered and ": with the next answer" or ": before it"), table.concat(log, " > "),
                ((shown or answered) and ShownFor(A, "target") or "nobody") .. " > nobody > nobody")
        end
    end
    -- The search finds Bert on another unit, but the frame stays with the focus, which they got
    -- and lost again after the roster changed. Their last answer still waits until they are back
    -- on the focus, and counts once.
    for _, alias in ipairs({ "party2", "target", "mouseover" }) do
        for _, case in ipairs({ { true, B }, { false, B }, { false, C } }) do
            for _, early in ipairs({ false, true }) do
                local combat, first = case[1], case[2]
                local what = ("%s, a new focus, answered for %s, gone but still %s, %s, %s"):format(at, first.name, alias,
                    combat and "in combat" or "without combat", Order(early))
                local function On(player)
                    t.Units({ focus = player, [alias] = B, party1 = alias == "party2" and A or nil,
                        party3 = alias == "party2" and C or nil })
                end
                t = BlizzardInspectWorld(client)
                t.Order(early)
                On(A)
                Inspect(t, A, "focus")
                t.world:Frames(60)
                if combat then Fight(t) end
                t.world:Fire("GROUP_ROSTER_UPDATE")
                On(B)
                t.Ready(first)
                if combat then t.world:Frames(6) end
                On(nil)
                t.Ready(B)
                if combat then t.world:Frames(6) end
                Settle(t)
                On(B)
                eq(what .. ": shown once when back", ("%s, on %s"):format(Seen(t, { false, B }), t.inspect.unit),
                    "Bert > nobody > nobody, on focus")
                eq(what .. ": no errors", Errors(t), "")
            end
        end
    end
    -- What the search found does not last like a group unit. The next roster change looks for that
    -- one first, whether it was there before or not, and the answer is still to be used.
    for _, alias in ipairs({ "target", "mouseover" }) do
        for _, combat in ipairs({ true, false }) do
            for _, early in ipairs({ false, true }) do
                for _, grouped in ipairs({ false, true }) do
                    local what = ("%s, a new focus, gone but still %s, %s, %s, then the roster, %s"):format(at, alias,
                        grouped and "in the group" or "in the group later", combat and "in combat" or "without combat",
                        Order(early))
                    local function On(player, party2) t.Units({ focus = player, [alias] = B, party2 = party2 and B or nil }) end
                    t = BlizzardInspectWorld(client)
                    t.Order(early)
                    On(A, grouped)
                    Inspect(t, A, "focus")
                    t.world:Frames(60)
                    if combat then Fight(t) end
                    t.world:Fire("GROUP_ROSTER_UPDATE")
                    On(B, grouped)
                    t.Ready(B)
                    On(nil, grouped)
                    t.Ready(B)
                    Settle(t)
                    On(nil, true)
                    t.world:Fire("GROUP_ROSTER_UPDATE")
                    t.world:Frames(60)
                    eq(what .. ": followed to the group unit", Shown(t), ShownFor(B, "party2"))
                    t.Units({ [alias] = C, party2 = B })
                    if alias == "target" then t.world:Fire("PLAYER_TARGET_CHANGED") end
                    Update(t)
                    eq(what .. ": and stays there", t.inspect.shown and Shown(t), ShownFor(B, "party2"))
                    eq(what .. ": no errors", Errors(t), "")
                end
            end
        end
    end

    -- If the frame goes with the player, their answer counts at once. The next one, for somebody
    -- else, does not replace it before the update.
    for _, combat in ipairs({ true, false }) do
        for _, early in ipairs({ false, true }) do
            local what = ("%s, answered while away, found, then somebody else's answer, %s, %s"):format(at,
                combat and "in combat" or "without combat", Order(early))
            t = combat and Open() or Calm()
            t.Order(early)
            t.Secret(true)
            Update(t)
            if combat then Move(t, SWAPPED) else t.Units(SWAPPED) end
            t.Ready(A)
            t.Secret(false)
            if combat then t.world:LeaveCombat() else Move(t, SWAPPED) end
            for _ = 1, 20 do
                if t.inspect.unit == "party2" then break end
                t.world:Frame()
            end
            t.Ready(C)
            t.world:Frames(60)
            eq(what .. ": shown", Shown(t), ShownFor(A, "party2"))
            eq(what .. ": no errors", Errors(t), "")
        end
    end

    -- Addons cannot read the player since the frame opened. An answer that Blizzard refuses does
    -- not name them, nor does the last one before QUI loaded for sure. The one that Blizzard takes
    -- does, and the search goes on for that player. By what opened the frame: no answer, or one
    -- before QUI loaded, which was for the given player.
    local function OpenUnnamed(how, combat, early)
        local w
        if how == "no answer" then
            w = OpenSecret()
            if not combat then w.world:LeaveCombat() end
        else
            w = LoadOpened("party1", how, {})
            w.Secret(true)
            if combat then Fight(w) end
        end
        w.Units(WITH_TARGET)
        w.Order(early)
        return w
    end
    for _, how in ipairs({ "no answer", {}, C, B, A }) do
        for _, combat in ipairs({ true, false }) do
            for _, early in ipairs({ false, true }) do
                local at = ("%s, never read, %s, %s, %s"):format(at, how == "no answer" and "shown without an answer" -- luacheck: ignore 431
                    or how.name and "loaded with an answer for " .. how.name or "loaded without an answer",
                    combat and "in combat" or "without combat", Order(early))
                for _, readable in ipairs({ false, true }) do
                    local what = ("%s, somebody else's answer, then the player's, %s"):format(at, readable and "readable" or "unreadable")
                    t = OpenUnnamed(how, combat, early)
                    Move(t, WITH_TARGET)
                    t.Ready(C)
                    if readable then t.Secret(false) end
                    t.Ready(A)
                    t.Units(WITH_TARGET_SWAPPED)
                    t.Secret(false)
                    eq(what .. ": followed", End(t), ShownFor(A, "party2"))
                    eq(what .. ": no errors", Errors(t), "")
                end
                -- Nobody moves, so neither does the frame.
                for _, before in ipairs({ true, false }) do
                    if how == "no answer" or not how.name then
                        local what = ("%s, only somebody else's answer %s the roster"):format(at, before and "before" or "after")
                        t = OpenUnnamed(how, combat, early)
                        if before then t.Ready(C) end
                        Move(t, WITH_TARGET)
                        if not before then t.Ready(C) end
                        t.Secret(false)
                        eq(what .. ": nobody else is shown", End(t), "//, no overlay, border, on party1")
                        t.Ready(A)
                        t.world:Frames(10)
                        eq(what .. ": shown with their own", Shown(t), ShownFor(A, "party1"))
                        eq(what .. ": no errors", Errors(t), "")
                    end
                end
            end
        end
    end
    -- QUI loads with an answer that was for the player, and Blizzard takes another one for them,
    -- before the roster changes or after. That makes them known. The roster did not move the
    -- next one with the focus, so the frame stays there, wherever else that player is.
    for _, alias in ipairs({ "target", "party2", "mouseover" }) do
        for _, combat in ipairs({ true, false }) do
            for _, early in ipairs({ false, true }) do
                for _, before in ipairs({ true, false }) do
                    local what = ("%s, loaded with the focus's answer, confirmed %s the roster, a new focus, gone but still %s, %s, %s")
                        :format(at, before and "before" or "after", alias, combat and "in combat" or "without combat", Order(early))
                    local function On(player) t.Units({ focus = player, [alias] = B }) end
                    t = LoadOpened("focus", A, {})
                    t.Order(early)
                    On(A)
                    t.Secret(true)
                    if combat then Fight(t) end
                    if before then t.Ready(A) end
                    t.world:Fire("GROUP_ROSTER_UPDATE")
                    if not before then t.Ready(A) end
                    On(B)
                    t.Ready(B)
                    On(nil)
                    t.Secret(false)
                    End(t)
                    StaysOnFocus(t, what)
                end
            end
        end
    end
    -- The answer before QUI loaded was for the target. Blizzard does not take another one for
    -- them, so nobody is known and the frame stays with its unit. A search that is over by then
    -- changes nothing.
    for _, combat in ipairs({ true, false }) do
        for _, early in ipairs({ false, true }) do
            for _, searched in ipairs({ false, true }) do
                local what = ("%s, loaded with the target's answer, refused%s, %s, %s"):format(at,
                    searched and " after a search" or "", combat and "in combat" or "without combat", Order(early))
                t = LoadOpened("party1", C, {})
                t.Order(early)
                t.Units(WITH_TARGET)
                if searched then
                    t.Secret(true)
                    Move(t, WITH_TARGET)
                    End(t)
                end
                t.Secret(A)
                if combat then Fight(t) end
                t.Ready(C)
                t.Secret(false)
                Move(t, WITH_TARGET)
                eq(what .. ": the frame stays", End(t), "//, no overlay, border, on party1")
                t.Ready(A)
                t.world:Frames(10)
                eq(what .. ": shown with their own", Shown(t), ShownFor(A, "party1"))
                eq(what .. ": no errors", Errors(t), "")
            end
            -- During a search that says nothing: the answer may have been for the player, who has
            -- another unit now.
            local what = ("%s, loaded with the player's answer, refused while they are away, %s, %s"):format(at,
                combat and "in combat" or "without combat", Order(early))
            t = LoadOpened("party1", A, {})
            t.Order(early)
            t.Units(WITH_TARGET)
            t.Secret(true)
            if combat then Fight(t) end
            Move(t, WITH_TARGET_SWAPPED)
            t.Ready(A)
            t.Secret(false)
            eq(what .. ": followed", End(t), ShownFor(A, "party2"))
            eq(what .. ": no errors", Errors(t), "")
        end
    end
    -- Without Blizzard's word for it the first answer has to do. By why there is none.
    for _, why in ipairs({ "does not listen", "does not say if it listens", "has no UpdateTabs" }) do
        for _, early in ipairs({ false, true }) do
            local what = ("%s, never read, the frame %s, %s"):format(at, why, Order(early))
            local function OpenUntold()
                local w = BlizzardInspectWorld(client, function(_, frame)
                    if why == "does not say if it listens" then frame.IsEventRegistered = false end
                    if why ~= "has no UpdateTabs" then return end
                    local UpdateTabs, OnEvent = frame.UpdateTabs, frame.scripts.OnEvent
                    frame.UpdateTabs = nil
                    frame:SetScript("OnEvent", function(self, ...)
                        self.UpdateTabs = UpdateTabs
                        OnEvent(self, ...)
                        self.UpdateTabs = nil
                    end)
                end)
                w.Order(early)
                w.Units(WITH_TARGET)
                w.env.InspectFrame_Show("party1")
                if why == "does not listen" then w.inspect:UnregisterEvent("INSPECT_READY") end
                w.Secret(true)
                return w
            end
            t = OpenUntold()
            t.inspect:Show()
            Fight(t)
            t.Ready(A)
            t.Ready(C)
            Move(t, WITH_TARGET_SWAPPED)
            t.Secret(false)
            End(t)
            eq(what .. ": the first answer is followed", t.inspect.unit, "party2")
            eq(what .. ": no errors", Errors(t), "")
            if why ~= "has no UpdateTabs" then
                t = OpenUntold()
                check(what .. ": an answer for the hidden frame is no error", pcall(t.Ready, A))
                t.Secret(false)
                t.inspect:Show()
                t.world:Frames(60)
                Update(t)
                eq(what .. ": and shown", Shown(t), ShownFor(A, "party1"))
            end
        end
    end
    -- The skin is turned on later, while the frame is shown. Anna, who opened it, is known from the
    -- answers before that, also from the one that QUI heard first, with the frame still hidden.
    for _, hidden in ipairs({ false, true }) do
        t = BlizzardInspectWorld(client, function(env, frame)
            local world, general = frame.world, { skinInspectFrame = false }
            world.ns.Addon.db = { profile = { general = general } }
            local OnAddOnLoaded = world.ns.SkinBase.OnAddOnLoaded
            world.ns.SkinBase.OnAddOnLoaded = function(_, callback)
                world.ns.SkinBase.OnAddOnLoaded = OnAddOnLoaded -- frames/inspect.lua comes next
                callback()
                local UnitGUID, heard = env.UnitGUID, world.listeners.INSPECT_READY
                env.InspectFrame_Show("target")
                if hidden then
                    heard[1], heard[2] = heard[2], heard[1]
                    world:Fire("INSPECT_READY", A.guid)
                    heard[1], heard[2] = heard[2], heard[1]
                end
                env.UnitGUID = function() return SECRET end
                if not hidden then
                    frame:Show()
                    world:Fire("INSPECT_READY", A.guid)
                    world:Fire("INSPECT_READY", C.guid)
                end
                general.skinInspectFrame = nil
                callback()
                env.UnitGUID = UnitGUID
            end
        end)
        local what = ("%s, never read, skinned later, %s"):format(at, hidden and "answered while hidden" or "answered while shown")
        t.Secret(true)
        t.Ready(C)
        Move(t, { target = B, party1 = C, party2 = A })
        t.Secret(false)
        t.world:Frames(60)
        eq(what .. ": followed", t.inspect.unit, "party2")
        eq(what .. ": no errors", Errors(t), "")
    end
end

do
    -- modules/qol/blizzard_mover.lua: a panel that could not take its saved
    -- position in combat is dragged before the tick that applies it.
    local world, queue = NewWorld()
    local env, ns = world.env, world.ns
    local rows = {
        PanelA = { point = "CENTER", x = 10, y = 20 },
        PanelB = { point = "CENTER", x = 30, y = 40 },
    }
    ns.Helpers.GetProfile = function()
        return { blizzardMover = {
            enabled = true, requireModifier = false, scaleEnabled = false, positionPersistence = "reset", frames = rows,
        } }
    end
    ns.Helpers.FrameMutationRestricted = function(frame) return frame.guarded == true end
    env.C_AddOns = { IsAddOnLoaded = function() return false end }
    local strips, calls = {}, {}
    env.CreateFrame = function(kind, name, parent)
        local frame = world:NewFrame(kind, name)
        if parent then strips[parent] = strips[parent] or frame end
        function frame.IsMouseOver() return false end
        return frame
    end
    local function Panel(name)
        local panel = world:NewFrame("Frame", name)
        for _, getter in ipairs({ "IsProtected", "IsMouseOver", "IsMovable", "IsMouseEnabled", "IsClampedToScreen",
            "IsUserPlaced" }) do
            panel[getter] = function() return false end
        end
        function panel.GetName() return name end
        function panel.GetNumPoints() return 1 end
        function panel:GetPoint() return "CENTER", env.UIParent, "CENTER", self.x or 0, self.y or 0 end
        function panel.GetSize() return 100, 100 end
        function panel.GetScale() return 1 end
        function panel.SetUserPlaced() end
        function panel:SetPoint(_, _, _, x, y)
            assert(not (world.combat and self.guarded), "SetPoint during combat")
            self.x, self.y = x, y
            calls[#calls + 1] = name .. ".place"
        end
        function panel.StartMoving() calls[#calls + 1] = name .. ".drag" end
        function panel.StopMovingOrSizing() end
        return panel
    end
    local a, b = Panel("PanelA"), Panel("PanelB")
    world:Load("modules/qol/blizzard_mover.lua")
    local M = ns.QUI_BlizzardMover
    M.functions.InitDB()
    for _, name in ipairs({ "PanelA", "PanelB" }) do
        M.functions.RegisterFrame({ id = name, label = name, group = "system", names = { name },
            useRootHandle = true, defaultEnabled = true })
    end
    world:Frames(3)
    a.guarded, b.guarded = true, true

    world:EnterCombat()
    M.functions.applyFrameSettings(a, M.functions.GetEntryForFrameName("PanelA"))
    M.functions.applyFrameSettings(b, M.functions.GetEntryForFrameName("PanelB"))
    check("mover: panels guarded in combat wait", queue.IsPending("BlizzardMover"))
    world:LeaveCombat()
    calls = {}
    strips[a]:Run("OnDragStart", "LeftButton")
    eq("mover: the saved position lands before the drag starts", Joined(calls), "PanelA.place PanelA.drag")
    check("mover: the other panel's work is still queued", queue.IsPending("BlizzardMover"))
    -- Another panel asking to wait for the *next* fight must not take PanelB along.
    M.functions.deferApply(a, M.functions.GetEntryForFrameName("PanelA"))
    M.variables.pendingApply[a] = nil
    world:Frame()
    eq("mover: the tick leaves the dragged panel alone and serves the other",
        Joined(calls), "PanelA.place PanelA.drag PanelB.place")
    eq("mover: idle again", world:Registered() + world:Ticking(), 0)

    -- Nothing else waits: the drag withdraws the flush.
    strips[a]:Run("OnDragStop", "LeftButton")
    world:EnterCombat()
    M.functions.applyFrameSettings(a, M.functions.GetEntryForFrameName("PanelA"))
    world:LeaveCombat()
    calls = {}
    strips[a]:Run("OnDragStart", "LeftButton")
    eq("mover: the last waiting panel lands before its drag", Joined(calls), "PanelA.place PanelA.drag")
    check("mover: which cancels the flush", not queue.IsPending("BlizzardMover"))
    eq("mover: and drops the listener and the tick", world:Registered() + world:Ticking(), 0)
    strips[a]:Run("OnDragStop", "LeftButton")

    -- A panel with nothing waiting is not touched on behalf of another.
    world:EnterCombat()
    M.functions.applyFrameSettings(b, M.functions.GetEntryForFrameName("PanelB"))
    world:LeaveCombat()
    calls = {}
    strips[a]:Run("OnDragStart", "LeftButton")
    world:Frame()
    eq("mover: a settled panel is dragged from where it is", Joined(calls), "PanelA.drag PanelB.place")
    strips[a]:Run("OnDragStop", "LeftButton")

    -- A panel that still waits for its hooks keeps the flush alive.
    world:EnterCombat()
    M.functions.applyFrameSettings(a, M.functions.GetEntryForFrameName("PanelA"))
    local c = Panel("PanelC")
    c.guarded = true
    M.functions.RegisterFrame({ id = "PanelC", label = "PanelC", group = "system", names = { "PanelC" },
        useRootHandle = true, defaultEnabled = true })
    M.functions.TryHookEntry("PanelC")
    check("mover: a panel met in combat gets no handle yet", strips[c] == nil)
    world:LeaveCombat()
    strips[a]:Run("OnDragStart", "LeftButton")
    check("mover: a drag leaves it queued", queue.IsPending("BlizzardMover"))
    world:Frame()
    check("mover: and the tick hooks it", strips[c] ~= nil and not queue.IsPending("BlizzardMover"))
    eq("mover: no errors", table.concat(world.errors, " | "), "")
end

do
    -- The same on a client without restricted execution. There Blizzard's own panel
    -- manager places protected panels, always all open ones at once.
    local world, queue = NewWorld()
    local env, ns = world.env, world.ns
    local KEY = "BlizzardMover"
    local settings = { enabled = true, requireModifier = false, scaleEnabled = false, positionPersistence = "close",
        frames = {} }
    ns.Client = { restrictedExecutionUnavailable = true }
    ns.Helpers.GetProfile = function() return { blizzardMover = settings } end
    ns.Helpers.FrameMutationRestricted = function(frame) return frame:IsProtected() end
    env.C_AddOns = { IsAddOnLoaded = function() return false end }
    env.UIParent.GetEffectiveScale = function() return 1 end
    env.UIParent.width, env.UIParent.height = 1000, 800
    local strips, calls = {}, {}
    env.CreateFrame = function(kind, name, parent)
        local frame = world:NewFrame(kind, name)
        if parent then strips[parent] = strips[parent] or frame end
        function frame.IsMouseOver() return false end
        return frame
    end

    -- Blizzard_UIParentPanelManager: lays out every slot, whoever asked for it.
    local slots, open = {}, { "left", "right" }
    env.UIPanelWindows = { PanelA = { area = "left", xoffset = 1, yoffset = 2 },
        PanelB = { area = "right", xoffset = 3, yoffset = 4 } }
    env.GetUIPanel = function(slot) return slots[slot] end
    env.GetUIPanelLayoutAttribute = function() return 0 end
    env.SetUIPanelAttribute = function(frame, name, value)
        assert(not world.combat, "SetUIPanelAttribute during combat")
        frame.attributes["UIPanelLayout-" .. name] = value
    end
    env.UpdateUIPanelPositions = function()
        assert(not world.combat, "UpdateUIPanelPositions during combat")
        for _, slot in ipairs(open) do
            local frame = slots[slot]
            if frame then
                frame.x, frame.y = frame.attributes["UIPanelLayout-xoffset"], frame.attributes["UIPanelLayout-yoffset"]
                calls[#calls + 1] = frame:GetName() .. ".layout"
            end
        end
    end
    local function Panel(name, slot)
        local panel = world:NewFrame("Frame", name)
        local defaults = env.UIPanelWindows[name]
        panel.protected = true
        panel.attributes = { ["UIPanelLayout-defined"] = true, ["UIPanelLayout-area"] = defaults.area,
            ["UIPanelLayout-xoffset"] = defaults.xoffset, ["UIPanelLayout-yoffset"] = defaults.yoffset }
        for _, getter in ipairs({ "IsMouseOver", "IsMovable", "IsMouseEnabled", "IsClampedToScreen", "IsUserPlaced" }) do
            panel[getter] = function() return false end
        end
        function panel:IsProtected() return self.protected end
        function panel:GetAttribute(key) return self.attributes[key] end
        function panel.GetName() return name end
        function panel.GetNumPoints() return 1 end
        function panel:GetPoint() return "TOPLEFT", env.UIParent, "TOPLEFT", self.x, self.y end
        function panel.GetSize() return 100, 100 end
        function panel.GetScale() return 1 end
        function panel.GetEffectiveScale() return 1 end
        function panel.SetUserPlaced() end
        function panel.StartMoving() calls[#calls + 1] = name .. ".drag" end
        function panel:StopMovingOrSizing() self.x, self.y = 400, -300 end
        slots[slot] = panel
        return panel
    end
    local a, b = Panel("PanelA", "left"), Panel("PanelB", "right")
    env.UpdateUIPanelPositions()
    world:Load("modules/qol/blizzard_mover.lua")
    local M = ns.QUI_BlizzardMover
    M.functions.InitDB()
    for _, name in ipairs({ "PanelA", "PanelB" }) do
        M.functions.RegisterFrame({ id = name, label = name, group = "system", names = { name },
            useRootHandle = true, defaultEnabled = true })
    end
    world:Frames(3)

    local function Place(name, x, y)
        M.variables.openPositions[name] = { point = "TOPLEFT", x = x, y = y }
        M.functions.applyFrameSettings(env[name], M.functions.GetEntryForFrameName(name))
    end
    local function Position(panel) return panel.x .. " " .. panel.y end
    local function BothMoved()
        slots.left, slots.right = a, b
        Place("PanelA", 100, -100)
        Place("PanelB", 200, -200)
        assert(Position(a) == "100 -100" and Position(b) == "200 -200")
    end
    local function Drag(panel)
        calls = {}
        strips[panel]:Run("OnDragStart", "LeftButton")
    end
    -- Anything after the drag began would tear the panel off the cursor.
    local function AfterDrag()
        local text = Joined(calls)
        return text:sub(select(2, text:find(".drag", 1, true)) + 1)
    end

    local flush, flushes = M.functions.flushCombatWork, 0
    M.functions.flushCombatWork = function()
        flushes = flushes + 1
        flush()
    end
    BothMoved()
    Drag(a)
    eq("native mover: a drag with nothing waiting just starts", Joined(calls) .. flushes, "PanelA.drag0")
    strips[a]:Run("OnDragStop", "LeftButton")

    -- One panel waits for its native layout.
    BothMoved()
    slots.right = nil
    M.variables.openPositions.PanelB = nil
    M.functions.applyFrameSettings(b, M.functions.GetEntryForFrameName("PanelB"))
    world:EnterCombat()
    M.functions.ClearSessionPositions()
    eq("native mover: a reset in combat waits", tostring(queue.IsPending(KEY)) .. " " .. Position(a), "true 100 -100")
    world:LeaveCombat()
    Drag(a)
    eq("native mover: the native layout lands before the drag starts", Joined(calls), "PanelA.layout PanelA.drag")
    eq("native mover: at Blizzard's own offsets", Position(a), "1 2")
    check("native mover: which cancels the flush", not queue.IsPending(KEY))
    eq("native mover: and drops the listener and the tick", world:Registered() + world:Ticking(), 0)
    world:Frames(3)
    eq("native mover: no tick moves the dragged panel", AfterDrag(), "")
    strips[a]:Run("OnDragStop", "LeftButton")
    eq("native mover: it stays where it was dropped", Position(a), "400 -300")
    world:EnterCombat()
    world:LeaveCombat()
    world:Frames(3)
    eq("native mover: also after the next fight", Position(a), "400 -300")

    -- The other panel's restore lays out both, so it cannot stay behind.
    BothMoved()
    world:EnterCombat()
    M.functions.ClearSessionPositions()
    world:LeaveCombat()
    Drag(a)
    world:Frames(3)
    eq("native mover: another panel's restore does not land in the drag", AfterDrag(), "")
    eq("native mover: but before it", Position(b), "3 4")
    check("native mover: with nothing left to flush", not queue.IsPending(KEY))
    strips[a]:Run("OnDragStop", "LeftButton")

    -- Neither can its saved position.
    BothMoved()
    world:EnterCombat()
    Place("PanelB", 250, -250)
    world:LeaveCombat()
    Drag(a)
    world:Frames(3)
    eq("native mover: nor does another panel's saved position", AfterDrag(), "")
    eq("native mover: which also landed first", Position(b), "250 -250")
    strips[a]:Run("OnDragStop", "LeftButton")

    -- A panel that may move in combat, while the other one waits for combat to end.
    BothMoved()
    world:EnterCombat()
    M.functions.ClearSessionPositions()
    a.protected = false
    flushes = 0
    Drag(a)
    check("native mover: a drag in combat leaves the queued restore alone",
        queue.IsPending(KEY) and Position(b) == "200 -200" and flushes == 0)
    a.protected = true
    strips[a]:Run("OnDragStop", "LeftButton")
    world:LeaveCombat()
    world:Frame()
    eq("native mover: which lands after combat", Position(b), "3 4")
    eq("native mover: idle again", world:Registered() + world:Ticking(), 0)
    eq("native mover: no errors", table.concat(world.errors, " | "), "")
end

do
    -- modules/skinning/dispatcher.lua: somebody else loads the addon while a
    -- request for it waits. Every caller hears the same answer, once.
    local world, queue = NewWorld()
    local env, ns = world.env, world.ns
    local loaded, native = {}, {}
    env.C_AddOns = {
        IsAddOnLoaded = function(name) return loaded[name] == true, loaded[name] == true end,
        LoadAddOn = function(name)
            assert(not world.combat, "LoadAddOn during combat")
            native[#native + 1] = name
            loaded[name] = name ~= "Broken" or nil
            return loaded[name]
        end,
    }
    ns.Client = { isForever = false }
    world:Load("core/uikit.lua")
    world:Load("modules/skinning/dispatcher.lua")
    local skinningOn = true
    ns.IsSkinningEnabled = function() return skinningOn end
    local dispatcher = ns.SkinDispatcher
    dispatcher:Activate()

    local answers, wanted
    local function Wanted() return wanted end
    local function Request(addon, label)
        return dispatcher:SafeLoadAddOn(addon, function(ok) answers[#answers + 1] = label .. "=" .. tostring(ok) end, Wanted)
    end
    local function LoadedElsewhere(addon)
        loaded[addon] = true
        world:Fire("ADDON_LOADED", addon)
    end
    local function Start(addon)
        answers, wanted, native = {}, true, {}
        world:EnterCombat()
        eq("addon load: " .. addon .. " waits for combat to end", Request(addon, "first"), false)
        eq("addon load: unanswered", #answers + #native, 0)
        return "loadAddOn:" .. addon
    end
    local function Settled(label, key)
        check(label .. ": the queued task is gone", not queue.IsPending(key))
        eq(label .. ": nothing is listed as waiting", dispatcher:GetStats().pendingCombatCount, 0)
        eq(label .. ": no listener, no tick", world:Registered() + world:Ticking(), 0)
        local before = Joined(answers)
        world:Frames(3)
        eq(label .. ": nobody is answered twice", Joined(answers), before)
        eq(label .. ": no error", table.concat(world.errors, " | "), "")
    end

    local key = Start("AddonA")
    world:LeaveCombat()
    LoadedElsewhere("AddonA")
    wanted = false
    eq("addon load: a request after an external load succeeds at once", Request("AddonA", "second"), true)
    eq("addon load: and answers everyone alike, in order", Joined(answers), "first=true second=true")
    Settled("addon load, second request", key)
    eq("addon load: without a native load", #native, 0)

    for _, still in ipairs({ true, false }) do
        local addon = still and "AddonB" or "AddonB2"
        key = Start(addon)
        world:LeaveCombat()
        LoadedElsewhere(addon)
        wanted = still
        world:Frame()
        eq("addon load: the tick alone finds the addon loaded", Joined(answers), "first=true")
        eq("addon load: and does not load it again", #native, 0)
        Settled("addon load, tick alone", key)
    end

    key = Start("AddonB3")
    world:LeaveCombat()
    wanted = false
    world:Frame()
    eq("addon load: the tick loads nothing nobody wants any more", Joined(answers) .. #native, "first=false0")
    Settled("addon load, unwanted", key)

    key = Start("AddonC")
    LoadedElsewhere("AddonC")
    eq("addon load: the same while combat lasts", Request("AddonC", "second"), true)
    eq("addon load: answers everyone", Joined(answers), "first=true second=true")
    Settled("addon load, in combat", key)
    world:LeaveCombat()

    key = Start("AddonD")
    LoadedElsewhere("AddonD")
    skinningOn = false
    world:LeaveCombat()
    world:Frame()
    eq("addon load: loaded is loaded, also with skinning off", Joined(answers), "first=true")
    Settled("addon load, skinning off", key)

    key = Start("AddonE")
    world:LeaveCombat()
    world:Frame()
    eq("addon load: with skinning off nothing is loaded", Joined(answers) .. #native, "first=false0")
    Settled("addon load, refused", key)
    skinningOn = true

    -- Nobody else loaded it: the first request after combat does, for all of them.
    key = Start("AddonF")
    Request("AddonF", "second")
    world:LeaveCombat()
    eq("addon load: a request before the tick loads at once", Request("AddonF", "third"), true)
    eq("addon load: for everyone", Joined(answers) .. " " .. Joined(native), "first=true second=true third=true AddonF")
    Settled("addon load, before the tick", key)
    eq("addon load: once", #native, 1)

    key = Start("Broken")
    world:LeaveCombat()
    world:Frame()
    eq("addon load: a load that fails says so", Joined(answers) .. " " .. #native, "first=false 1")
    Settled("addon load, failed", key)

    -- An answered request leaves nothing behind that could hold up the next one.
    key = Start("Broken")
    world:LeaveCombat()
    world:Frame()
    eq("addon load: it can be asked for again", Joined(answers) .. " " .. #native, "first=false 1")
    Settled("addon load, asked again", key)
end

do
    -- modules/minimap/minimap.lua: the button drawer is built again before its
    -- queued setup runs. Repeating it would hide the toggle under the cursor.
    local world, queue = NewWorld()
    local env, ns = world.env, world.ns
    local settings = { enabled = true, buttonDrawer = { enabled = true, autoHideToggle = true } }
    ns.Helpers.GetModuleDB = function() return settings end
    ns.Helpers.CreateDBGetter = function() return function() return {} end end
    env.Minimap = world:NewFrame()
    env.C_AddOns = { IsAddOnLoaded = function() return false end }
    world:Load("modules/minimap/minimap.lua")
    local setup = Local(ns.Addon.Minimap._FlushCombatWork, "SetupButtonDrawer")
    local toggle = world:NewFrame()
    for i = 1, 60 do
        local name, value = debug.getupvalue(setup, i)
        if not name then break end
        if name == "drawerToggleButton" then
            debug.setupvalue(setup, i, toggle)
        elseif type(value) == "function" and name:find("Drawer", 1, true) or name == "ScanAndCollectButtons" then
            debug.setupvalue(setup, i, function() end)
        end
    end
    world:EnterCombat()
    setup()
    check("minimap: the drawer setup waits for combat to end", queue.IsPending("Minimap.CombatWork"))
    world:LeaveCombat()
    setup()
    eq("minimap: a newer setup hides the toggle", toggle.alpha, 0)
    toggle:SetAlpha(1) -- the player hovers the minimap
    world:Frames(3)
    eq("minimap: the tick does not hide it again", toggle.alpha, 1)
    eq("minimap: idle again", world:Registered() + world:Ticking(), 0)
end

---------------------------------------------------------------------------
print("\n13. Protected work lands on frame 0")
---------------------------------------------------------------------------
do
    local world, queue = NewWorld()
    local env, ns = world.env, world.ns
    local profile = { quiGroupFrames = { enabled = true } }
    ns.Helpers.CreateDBGetter = function(key) return function() return profile[key] end end
    env.IsInRaid = function() return false end
    env.IsInGroup = function() return true end
    env.PartyFrame = world:NewFrame()
    env.PartyFrame.parent = env.UIParent
    world:Load("QUI_GroupFrames/groupframes/groupframes_blizzard.lua")
    world:EnterCombat()
    ns.QUI_GroupFrameBlizzard:HideBlizzardFrames()
    eq("group frames: Blizzard's party frame stays put in combat", env.PartyFrame.parent, env.UIParent)
    world:LeaveCombat()
    eq("group frames: frame 0 moves it to the hidden parent", env.PartyFrame.parent, env.QUI_GroupFramesHiddenParent)
    eq("group frames: with nothing left to tick", world:Registered() + world:Ticking(), 0)

    world:EnterCombat()
    ns.QUI_GroupFrameBlizzard:RestoreBlizzardFrames()
    world:LeaveCombat()
    eq("group frames: frame 0 gives it back", env.PartyFrame.parent, env.UIParent)

    local general = { skinObjectiveTracker = true, objectiveTrackerHeight = 420, objectiveTrackerWidth = 300 }
    ns.Helpers.GetCore = function() return { db = { profile = { general = general } } } end
    ns.SkinBase = {}
    local tracker = world:NewFrame("Frame", "ObjectiveTrackerFrame")
    tracker.width, tracker.height = 260, 800
    function tracker:SetHeight(height)
        assert(not world.combat, "SetHeight during combat")
        self.height = height
    end
    function tracker:SetWidth(width)
        assert(not world.combat, "SetWidth during combat")
        self.width = width
    end
    function tracker:IsProtected() return true end
    world:Load("modules/skinning/gameplay/objectivetracker.lua")
    world.timers = {}
    world:EnterCombat()
    Local(env.QUI_RefreshObjectiveTracker, "ApplyLayoutSettingsSafely")(general)
    check("objective tracker: a protected resize waits for combat to end",
        tracker.height == 800 and tracker.width == 260 and queue.IsPending("ObjectiveTracker.Layout"))
    world:LeaveCombat()
    check("objective tracker: frame 0 applies both dimensions", tracker.height == 420 and tracker.width == 300,
        tracker.width .. "x" .. tracker.height)
    eq("objective tracker: the repaint is left to the next frame", #world.timers, 1)
    eq("objective tracker: without a queue tick", world:Registered() + world:Ticking(), 0)
    eq("frame 0 work raised no error", table.concat(world.errors, " | "), "")
end

---------------------------------------------------------------------------
print("\n14. Retries that wait for the next combat end")
---------------------------------------------------------------------------
do
    local world, queue = NewWorld()
    local env, ns = world.env, world.ns

    -- modules/dungeon/map_teleports.lua: the client refuses the cooldown.
    ns.Helpers.CreateDBGetter = function() return function() return { worldMapTeleports = true } end end
    ns.DungeonData = {
        GetTeleportSpellID = function() return 100 end,
        GetShortName = function() return "DGN" end,
    }
    env.WorldMapFrame = world:NewFrame()
    env.C_ChallengeMode = {
        GetMapTable = function() return { 1 } end,
        GetMapUIInfo = function() return "Dungeon", nil, nil, 1 end,
    }
    env.IsSpellKnown = function() return true end
    local refuse, applied = true, 0
    env.C_Spell = { GetSpellCooldownDuration = function() return {} end }
    ns.Helpers.ApplyCooldownFromStart = function()
        if refuse then return false end
        applied = applied + 1
        return true
    end
    ns.WhenLoggedIn = function(fn) fn() end
    world:Load("modules/dungeon/map_teleports.lua")
    env.WorldMapFrame:Run("OnShow")
    check("map teleports: a refused cooldown is queued", queue.IsPending("MapTeleports.Cooldowns"))
    eq("map teleports: without ticking out of combat", world:Ticking(), 0)
    world:Fire("SPELL_UPDATE_COOLDOWN")
    world:Frames(3)
    eq("map teleports: also when refused again", world:Ticking(), 0)
    refuse = false
    world:EnterCombat()
    world:LeaveCombat()
    world:Frame()
    eq("map teleports: the next combat end retries once", applied, 1)
    eq("map teleports: and parks", world:Registered() + world:Ticking(), 0)

    -- QUI_ActionBars/actionbars/buffborders.lua: an incomplete container pass.
    local element = { mode = "filterStrip", anchor = "TOPRIGHT" }
    local complete, passes = false, 0
    ns.Addon.AuraSkin = {
        ConfigureEnchantments = function(container) container._quiEnchantsAdded = true end,
        LayoutAnchor = function() return "TOPRIGHT" end,
    }
    ns.AuraElements = {
        NewFilterStripElement = function() return {} end,
        EnsureSeeded = function() end,
        ActiveElementsForSpec = function() return { element } end,
    }
    ns.AuraGlue = {
        ElementProfile = function() return { maxPerRow = 1, maxIcons = 1, iconSize = 10, spacing = 0 } end,
        ElementGroups = function() return {} end,
        RunConfigPass = function()
            passes = passes + 1
            return complete
        end,
    }
    ns.AuraSlots = { Park = function() end }
    ns.Helpers.GetModuleSettings = function() return { enableBuffs = true, enableDebuffs = true } end
    ns.Helpers.IsLayoutModeActive = function() return false end
    env.QUI = {}
    world:Load("QUI_ActionBars/actionbars/buffborders.lua")
    env.QUI.BuffBorders.Init()
    check("buff borders: an incomplete pass is queued", queue.IsPending("BuffBorders.Containers"))
    eq("buff borders: without ticking out of combat", world:Ticking(), 0)
    world:Frames(180) -- its own start-up passes, all still incomplete
    eq("buff borders: also after further incomplete passes", world:Ticking(), 0)
    local before = passes
    world:Frames(30)
    eq("buff borders: no pass runs until combat ends", passes, before)
    complete = true
    world:EnterCombat()
    world:LeaveCombat()
    check("buff borders: frame 0 of the next combat end retries", passes > before)
    eq("buff borders: and parks", world:Registered() + world:Ticking(), 0)
    eq("the retries raised no error", table.concat(world.errors, " | "), "")
end

-- modules/qol/loadout_switching.lua: combat may start and end while the client
-- works on a request, without any event in between.
for _, forever in ipairs({ false, true }) do
    local label = forever and "loadouts (Forever): " or "loadouts (Retail): "
    local world, queue = NewWorld()
    local env, ns = world.env, world.ns
    local context = { spec = 1, activity = "raid", label = "Raid" }
    local settings = { rules = {}, preferredGroups = {} }
    local rule = { gear = { id = 7 } }
    local messages, wearing, equips = {}, false, 0
    local commit = { active = 0, updated = false }
    ns.Addon.Print = function(_, message) messages[#messages + 1] = message end
    ns.Loadouts = {
        forever = forever,
        activities = { raid = { text = "Raid" } },
        Settings = function() return settings end,
        Context = function() return context end,
        Rule = function() return rule end,
        Find = function(list, id) return list[id] end,
        Specializations = function() return { { text = "One" }, { text = "Two" } } end,
        CheckGear = function() return wearing end,
        GearEquipped = function() return wearing end,
        Equip = function()
            assert(not world.combat, "equipment swap during combat")
            equips = equips + 1
            return true
        end,
        CheckTalents = function(_, spec)
            if forever then return spec == 2 end
            return commit.updated
        end,
        StartTalents = function(task)
            assert(not world.combat, "talent switch during combat")
            task.active = 99
            return true
        end,
        VerifyTalents = function() return commit.updated end,
        RollbackTalents = function() return true end,
    }
    env.UnitCastingInfo = function() end
    env.UnitChannelInfo = function() end
    world:Load("modules/qol/loadout_switching.lua")
    local M = ns.Loadouts
    local function Idle(what)
        local _, pending = M.Status()
        check(label .. what, not pending and not queue.IsPending("Loadouts") and world:Registered() == 0)
    end
    Idle("idle at load")

    M.Apply(1, "raid")
    eq(label .. "the swap was sent", equips, 1)
    check(label .. "waiting for it arms the combat-end retry", queue.IsPending("Loadouts"))
    eq(label .. "at the cost of one listener and no tick", world:Registered() .. " " .. world:Ticking(), "1 0")
    world:EnterCombat()
    wearing = true
    world:Frames(3)
    world:LeaveCombat()
    check(label .. "a retry stays armed while the request is open", select(2, M.Status()))
    world:Frames(30) -- half a second; the request itself would time out after twelve
    Idle("combat end alone completed the request")
    eq(label .. "with the result", messages[#messages], "One / Raid — Equipment set applied.")

    wearing = false
    M.Apply(1, "raid")
    check(label .. "armed again", queue.IsPending("Loadouts"))
    M.Cancel()
    Idle("cancelling the request cancels the retry")

    -- Still unfinished after one fight: the next one has to be heard too.
    M.Apply(1, "raid")
    world:EnterCombat()
    world:LeaveCombat()
    world:Frames(30)
    check(label .. "an unfinished request arms the next combat end", queue.IsPending("Loadouts")
        and world:Ticking() == 0)
    world:EnterCombat()
    wearing = true
    world:LeaveCombat()
    world:Frames(30)
    Idle("which then completes it")

    -- Requested in combat.
    wearing, equips = false, 0
    world:EnterCombat()
    M.Apply(1, "raid")
    eq(label .. "nothing is sent in combat", equips, 0)
    world:LeaveCombat()
    eq(label .. "nor on frame 0", equips, 0)
    world:Frames(30)
    eq(label .. "but soon after", equips, 1)
    wearing = true
    world:EnterCombat()
    world:LeaveCombat()
    world:Frames(30)
    Idle("and done")

    if forever then
        rule = nil
        M.Apply(2, "raid")
        check(label .. "a group cast arms it as well", queue.IsPending("Loadouts"))
        world:EnterCombat()
        context = { spec = 2, activity = "raid", label = "Raid" }
        world:LeaveCombat()
        world:Frames(30)
        Idle("combat end picks up the finished cast")
    else
        -- A cancelled request leaves the commit running in the client.
        rule = { build = { id = 5 } }
        M.Apply(1, "raid")
        M.Cancel()
        check(label .. "a commit that outlives its request stays armed",
            queue.IsPending("Loadouts") and not select(2, M.Status()))
        world:EnterCombat()
        commit.updated = true
        world:Fire("TRAIT_CONFIG_UPDATED", 99)
        world:Frames(30)
        check(label .. "its result is not read back in combat", queue.IsPending("Loadouts"))
        world:LeaveCombat()
        world:Frames(30)
        Idle("combat end settles the commit")
    end
end

---------------------------------------------------------------------------
print("\n15. Allocation")
---------------------------------------------------------------------------
do
    local world, queue = NewWorld()
    local frame, ran = nil, 0
    local tasks = {}
    for i = 1, 24 do tasks[i] = function() ran = ran + 1 end end

    -- The client's own calls cost nothing here, so only the queue is measured.
    queue.Enqueue("warm", tasks[1])
    frame = world.frames[#world.frames]
    world:Frame()
    local registered, onUpdate = false, false
    frame.RegisterEvent = function() registered = true end
    frame.UnregisterEvent = function() registered = false end
    frame.SetScript = function(_, _, fn) onUpdate = fn or false end
    local onEvent = frame.scripts.OnEvent

    local function Round()
        world.combat = true
        for i = 1, 24 do queue.Enqueue(i, tasks[i], i % 2 == 0 and "immediate" or "deferred") end
        queue.Enqueue(1, tasks[1], "immediate")
        queue.Enqueue(3, tasks[3], "deferred", true)
        queue.Cancel(5)
        queue.RunOrQueue(5, tasks[5])
        world.combat = false
        world.time = world.time + 1
        onEvent(frame, REGEN)
        while onUpdate do
            world.time = world.time + 1
            onUpdate(frame)
        end
        queue.RunOrQueue(6, tasks[6])
    end

    for _ = 1, 200 do Round() end
    ran = 0
    Round()
    eq("a measured round runs every task", ran, 25)
    check("a measured round ends idle", not registered and not onUpdate and not queue.HasPending())

    local best = math.huge
    for _ = 1, 5 do
        collectgarbage("collect")
        collectgarbage("collect")
        Round() -- Lua 5.1 drops dead table slots during a collection; settle once
        collectgarbage("stop")
        local before = collectgarbage("count")
        for _ = 1, 200 do Round() end
        local bytes = (collectgarbage("count") - before) * 1024
        collectgarbage("restart")
        if bytes < best then best = bytes end
    end
    print(("      %.2f bytes per round of 24 tasks"):format(best / 200))
    check("queueing and draining known keys allocates nothing", best / 200 < 1, best / 200)

    -- Collections must not make the entries grow again. LuaJIT now and then compiles
    -- a trace in between, a few KB that count as Lua memory too. Growing entries
    -- would show in every sample, so take the best one.
    local afterCollection = math.huge
    for _ = 1, 5 do
        local bytes = 0
        for _ = 1, 50 do
            collectgarbage("collect")
            collectgarbage("stop")
            local before = collectgarbage("count")
            Round()
            bytes = bytes + (collectgarbage("count") - before) * 1024
            collectgarbage("restart")
        end
        if bytes < afterCollection then afterCollection = bytes end
    end
    print(("      %.0f bytes over 50 rounds that each follow a full collection"):format(afterCollection))
    check("rounds after a collection allocate next to nothing", afterCollection < 1024, afterCollection)
end

---------------------------------------------------------------------------
print("\n16. PLAYER_REGEN_ENABLED registrations")
---------------------------------------------------------------------------
do
    -- RegisterEvent("PLAYER_REGEN_ENABLED") calls per file: { before #11, after },
    -- then the queue calls that replaced them: I(mmediate) or D(eferred), with a
    -- plus if out of combat the task waits for the next combat end.
    local BEFORE_TOTAL, AFTER_TOTAL = 132, 58
    local MIGRATED = {
        ["QUI_ActionBars/actionbars/actionbars_builder.lua"] = { 2, 0, "I I" },
        ["QUI_ActionBars/actionbars/buffborders.lua"] = { 1, 0, "I+" },
        ["QUI_ActionBars/actionbars/raidmarkers.lua"] = { 1, 0, "I" },
        ["QUI_ActionBars/actionbars/totems.lua"] = { 1, 0, "I+" },
        ["QUI_CDM/cdm/cdm_editmode_policy.lua"] = { 1, 0, "D" },
        ["QUI_CDM/cdm/cdm_resolvers.lua"] = { 1, 0, "I" },
        ["QUI_Chat/chat/blizzard_suppress.lua"] = { 1, 0, "I" },
        ["QUI_Chat/chat/chat.lua"] = { 1, 0, "D+ D+" },
        ["QUI_Chat/chat/combat_log_tab.lua"] = { 1, 0, "I" },
        ["QUI_Chat/chat/display_layer.lua"] = { 1, 0, "I+" },
        ["QUI_DamageMeter/damage_meter/damage_meter.lua"] = { 2, 1, "D" },
        ["QUI_GroupFrames/groupframes/groupframes.lua"] = { 2, 1, "I" },
        ["QUI_GroupFrames/groupframes/groupframes_blizzard.lua"] = { 1, 0, "I" },
        ["QUI_GroupFrames/groupframes/groupframes_clickcast.lua"] = { 1, 0, "I" },
        ["QUI_GroupFrames/groupframes/groupframes_editmode.lua"] = { 1, 0, "D" },
        ["QUI_GroupFrames/groupframes/groupframes_friendly_bosses.lua"] = { 1, 0, "I" },
        ["QUI_GroupFrames/groupframes/groupframes_party_targets.lua"] = { 1, 0, "I" },
        ["QUI_GroupFrames/groupframes/groupframes_pets.lua"] = { 1, 0, "I" },
        ["QUI_GroupFrames/groupframes/groupframes_targeted_spells.lua"] = { 1, 0, "I" },
        ["QUI_Nameplates/nameplates/cvars.lua"] = { 1, 0, "I" },
        ["QUI_UnitFrames/unitframes/unitframe_blizzard.lua"] = { 2, 0, "I I" },
        ["QUI_UnitFrames/unitframes/unitframes.lua"] = { 3, 2, "I" },
        ["core/addon_loader.lua"] = { 2, 0, "D D" },
        ["core/aura_glue.lua"] = { 1, 0, "I" },
        ["core/backdrop_deferred.lua"] = { 3, 0, "D+ D" },
        ["core/main.lua"] = { 4, 2, "D I+ I+" },
        ["core/scaling.lua"] = { 1, 0, "I+" },
        ["core/settings/conditional_overrides.lua"] = { 1, 0, "D" },
        ["core/uikit.lua"] = { 1, 0, "D" },
        ["core/utils.lua"] = { 1, 0, "I D+" },
        ["init.lua"] = { 1, 0 },
        ["modules/datatexts/datapanels.lua"] = { 1, 0, "D D D" },
        ["modules/datatexts/datatexts.lua"] = { 1, 0, "I" },
        ["modules/dungeon/map_teleports.lua"] = { 1, 0, "D+" },
        ["modules/dungeon/mplus_timer.lua"] = { 2, 1, "I" },
        ["modules/dungeon/teleport.lua"] = { 1, 0, "D+" },
        ["modules/infobar/infobar.lua"] = { 1, 0, "I I" },
        ["modules/infobar/travel.lua"] = { 2, 0, "I I" },
        ["modules/integrations/abilitytimeline.lua"] = { 1, 0 },
        ["modules/integrations/bigwigs.lua"] = { 1, 0 },
        ["modules/integrations/dandersframes.lua"] = { 1, 0 },
        ["modules/layout/layoutmode_stub.lua"] = { 2, 1, "I" },
        ["modules/minimap/minimap.lua"] = { 2, 0, "I D" },
        ["modules/qol/blizzard_mover.lua"] = { 1, 0, "D+" },
        ["modules/qol/consumablecheck.lua"] = { 5, 1, "I I" },
        ["modules/qol/focus_marker.lua"] = { 1, 0, "I" },
        ["modules/qol/healer_mana.lua"] = { 1, 0, "D" },
        ["modules/qol/merchant_grid.lua"] = { 1, 0, "I" },
        ["modules/qol/tooltip.lua"] = { 1, 0 },
        ["modules/skinning/character_pane/character.lua"] = { 1, 0, "D" },
        ["modules/skinning/character_pane/inspect.lua"] = { 1, 0, "D" },
        ["modules/skinning/frames/journals.lua"] = { 1, 0, "D" },
        ["modules/skinning/frames/overrideactionbar.lua"] = { 2, 0, "D" },
        ["modules/skinning/gameplay/objectivetracker.lua"] = { 1, 0, "I" },
        ["modules/skinning/gameplay/powerbaralt.lua"] = { 1, 0, "I" },
        ["modules/skinning/notifications/loot.lua"] = { 2, 0, "I I" },
        ["modules/trackers/preytracker.lua"] = { 1, 0, "D" },
        ["modules/trackers/spellscanner.lua"] = { 1, 0, "I" },
        ["modules/ui/uihider.lua"] = { 1, 0, "I I" },
        ["modules/utility/consumablemacros.lua"] = { 1, 0, "D" },
        ["modules/utility/keybinds.lua"] = { 1, 0, "I" },
    }
    -- These listed the event in a table and registered it in a loop.
    local TABLE_DRIVEN = {
        ["QUI_CDM/cdm/cdm_talent_conditions.lua"] = "I",
        ["modules/qol/loadout_switching.lua"] = "D+",
    }
    -- Real combat transitions. They have to hear every combat end.
    local TRANSITIONS = {
        "core/main.lua",
        "modules/dungeon/brez_counter.lua",
        "modules/qol/combattimer.lua",
        "modules/qol/crosshair.lua",
        "QUI_CDM/cdm/hud_visibility.lua",
        "QUI_UnitFrames/unitframes/castbar.lua",
    }

    local function Code(path)
        local text = readFile(path):gsub("%-%-%[(=*)%[.-%]%1%]", "")
        return (text:gsub("%-%-[^\n]*", ""))
    end
    local function Count(path)
        -- The capital R keeps UnregisterEvent out.
        local _, n = Code(path):gsub("RegisterEvent%(%s*[\"']PLAYER_REGEN_ENABLED[\"']", "")
        return n
    end

    local TIERS = { immediate = "I", deferred = "D" }
    local function Tiers(path)
        local tiers = {}
        for name, args in Code(path):gmatch("CombatQueue%.(%a+)(%b())") do
            local tier, hold = args:match('"(%a+)"%s*,?%s*(%a*)%s*%)$')
            if TIERS[tier] and (name == "Enqueue" or name == "RunOrQueue") then
                tiers[#tiers + 1] = TIERS[tier] .. (hold == "true" and "+" or "")
            end
        end
        return table.concat(tiers, " ")
    end

    local wrong, saved, moved = {}, 0, {}
    local function CheckTiers(path, want)
        local now = Tiers(path)
        if now ~= want then moved[#moved + 1] = ("%s: %s, want %s"):format(path, now, want) end
    end
    for path, counts in pairs(MIGRATED) do
        CheckTiers(path, counts[3] or "")
        local now = Count(path)
        saved = saved + counts[1] - counts[2]
        if now ~= counts[2] then wrong[#wrong + 1] = ("%s: %d, want %d"):format(path, now, counts[2]) end
    end
    CheckTiers("modules/integrations/integration_shared.lua", "I+")
    for path, tiers in pairs(TABLE_DRIVEN) do
        CheckTiers(path, tiers)
        if Code(path):find(REGEN, 1, true) then wrong[#wrong + 1] = path end
    end
    eq("no migrated file listens for combat end again", table.concat(wrong, "; "), "")
    eq("every task keeps its tier", table.concat(moved, "; "), "")
    eq("the per-file savings add up", BEFORE_TOTAL - saved, AFTER_TOTAL)

    local total, files = 0, 0
    local list = assert(io.popen("find init.lua core modules QUI_* -name '*.lua' -type f"))
    for path in list:lines() do
        files = files + 1
        total = total + Count(path)
    end
    list:close()
    check("the scan found the addon's sources", files > 300, files)
    print(("      RegisterEvent(\"%s\"): %d before, %d now"):format(REGEN, BEFORE_TOTAL, total))
    check("total registrations stay at or below " .. AFTER_TOTAL, total <= AFTER_TOTAL, total)

    for _, path in ipairs(TRANSITIONS) do
        check(path .. " still hears combat end directly", Code(path):find('"PLAYER_REGEN_ENABLED"', 1, true) ~= nil)
    end
    check("core/main.lua still gates anchoring on pending work",
        Code("core/main.lua"):find("HasPendingCombatWork", 1, true) ~= nil)

    local utils = Code("core/utils.lua")
    local first = assert(utils:find("local CombatQueue = {}", 1, true))
    local last = assert(utils:find("\nend\n", first, true))
    check("the queue adds no raw pcall site", not utils:sub(first, last):find("%f[%w_]pcall%s*%("))
    check("the queue needs no extra QUI.toc entry", not readFile("QUI.toc"):lower():find("combat_?queue"))
end

print(("\n%d passed, %d failed"):format(passed, failures))
if failures > 0 then os.exit(1) end
