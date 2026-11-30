-- shared/spaces.lua: non-blocking Space switching through Mission Control, shared by
-- WindowCycle and WindowManager.

local mock = require("mock_hs")

local SCREEN = { x = 0, y = 0, w = 3840, h = 1620 }

local function loadSpaces()
    return dofile(ROOT .. "/shared/spaces.lua")
end

local function setup(opts)
    opts = opts or {}
    local world = mock.new()
    local screen = world:addScreen{ name = "Main", frame = SCREEN, spaces = opts.spaces or { 1, 2 } }
    return world, loadSpaces(), screen
end

-- Start a switch and collect its result.
local function switch(Spaces, sid, opts)
    local result = {}
    result.handle = Spaces.switchTo(sid, opts, function(ok, info)
        result.calls = (result.calls or 0) + 1
        result.ok, result.info = ok, info
    end)
    return result
end

local function read(path)
    local f = assert(io.open(path, "rb"))
    local s = f:read("a")
    f:close()
    return s
end

describe("Spaces.switchTo", function()
    it("switches through Mission Control without hs.spaces.gotoSpace", function()
        local world, Spaces, screen = setup()
        local r = switch(Spaces, 2, { screen = screen })
        world:advance(1.5)
        eq(r.ok, true)
        eq(r.info.method, "fast")
        eq(hs.spaces.activeSpaceOnScreen(screen), 2)
        eq(world.gotoCalls, nil, "hs.spaces.gotoSpace not used")
        eq(world.mc.opens, 1)
        eq(world.mc.earlyClicks, 0)
        falsy(world.mc.windows, "Mission Control has closed")
    end)

    it("does nothing inside the call: the switch runs from timers", function()
        local world, Spaces, screen = setup()
        local r = switch(Spaces, 2, { screen = screen })
        eq(world.mc.opens, 0, "Mission Control not opened yet")
        eq(r.calls, nil)
        world:advance(0)
        eq(world.mc.opens, 1)
    end)

    it("clicks only once Mission Control has finished opening", function()
        local world, Spaces, screen = setup()
        switch(Spaces, 2, { screen = screen })
        world:advance(1.5)
        truthy(world.mc.lastClickAfter >= Spaces.DEFAULT_SETTLE - 1e-9,
            "clicked " .. tostring(world.mc.lastClickAfter) .. "s after opening")
        truthy(world.mc.lastClickAfter < Spaces.DEFAULT_SETTLE + 0.05, "but not much later")
    end)

    it("reports back after the Space changed and Mission Control has gone", function()
        local world, Spaces, screen = setup()
        local r = switch(Spaces, 2, { screen = screen })
        for _ = 1, 200 do
            if r.calls then break end
            world:advance(0.01)
        end
        eq(r.calls, 1)
        eq(hs.spaces.activeSpaceOnScreen(screen), 2)
        falsy(world.mc.windows)
        truthy(r.info.ms > 600 and r.info.ms < 800, "took " .. r.info.ms .. " ms")
    end)

    it("falls back to hs.spaces.gotoSpace when Mission Control ignores the click", function()
        local world, Spaces, screen = setup()
        local r = switch(Spaces, 2, { screen = screen, settle = 0.1 }) -- clicks mid-animation
        world:advance(3)
        eq(world.mc.earlyClicks, 1)
        eq(r.ok, true)
        eq(r.info.method, "classic")
        contains(r.info.detail, "click ignored")
        eq(world.gotoCalls, 1)
        eq(hs.spaces.activeSpaceOnScreen(screen), 2)
        eq(world.mc.toggledMidAnimation, 0)
    end)

    it("uses hs.spaces.gotoSpace when fast switching is off", function()
        local world, Spaces, screen = setup()
        local r = switch(Spaces, 2, { screen = screen, fast = false })
        world:advance(1)
        eq(r.ok, true)
        eq(r.info.method, "classic")
        eq(world.gotoCalls, 1)
        eq(world.mc.opens, 0)
    end)

    it("uses hs.spaces.gotoSpace without the Accessibility module", function()
        local world, Spaces, screen = setup()
        hs.axuielement = nil
        local r = switch(Spaces, 2, { screen = screen })
        world:advance(1)
        eq(r.info.method, "classic")
        eq(world.gotoCalls, 1)
    end)

    it("finds the display from the Space and clicks that display's bar", function()
        local world, Spaces = setup()
        local second = world:addScreen{ name = "Side", frame = { x = 3840, y = 0, w = 1920, h = 1080 }, spaces = { 21, 22 } }
        local r = switch(Spaces, 22) -- no screen given
        world:advance(1.5)
        eq(r.info.method, "fast")
        eq(hs.spaces.activeSpaceOnScreen(second), 22)
        eq(hs.spaces.activeSpaceOnScreen(world.screens[1]), 1, "the other display kept its Space")
    end)

    it("reports an unknown Space as a failure instead of throwing", function()
        local world, Spaces = setup()
        local r = switch(Spaces, 999)
        world:advance(1)
        eq(r.ok, false)
        contains(r.info.error, "no such space")
    end)

    it("reports 'already' without opening Mission Control", function()
        local world, Spaces, screen = setup()
        local r = switch(Spaces, 1, { screen = screen })
        world:advance(0.1)
        eq(r.ok, true)
        eq(r.info.method, "already")
        eq(world.mc.opens, 0)
    end)

    it("runs one switch at a time, even across spoons", function()
        local world, Spaces, screen = setup({ spaces = { 1, 2, 3 } })
        local OtherCopy = loadSpaces() -- another spoon's vendored copy
        local a = switch(Spaces, 2, { screen = screen })
        local b = switch(OtherCopy, 3, { screen = screen })
        world:advance(0.2)
        truthy(Spaces.busy() and OtherCopy.busy(), "both copies see the switch in flight")
        world:advance(3)
        eq(a.ok, true)
        eq(b.ok, true)
        eq(a.info.method, "fast")
        eq(b.info.method, "fast")
        eq(hs.spaces.activeSpaceOnScreen(screen), 3)
        eq(world.mc.opens, 2)
        eq(world.mc.toggledMidAnimation, 0, "never toggled Mission Control mid-animation")
        falsy(Spaces.busy())
    end)

    it("judges a queued switch against the Space the one before it left", function()
        local world, Spaces, screen = setup()
        local first = switch(Spaces, 2, { screen = screen })
        local second = switch(Spaces, 1, { screen = screen }) -- still on 1 now, but not once the first lands
        world:advance(3)
        eq(first.info.method, "fast")
        eq(second.info.method, "fast", "not 'already'")
        eq(hs.spaces.activeSpaceOnScreen(screen), 1, "the last request wins")
    end)

    it("waits for a Mission Control that's already closing", function()
        local world, Spaces, screen = setup()
        hs.spaces.toggleMissionControl() -- the user opened it ...
        world:advance(0.4)
        hs.spaces.toggleMissionControl() -- ... and is closing it
        local r = switch(Spaces, 2, { screen = screen })
        world:advance(2)
        eq(r.info.method, "fast")
        eq(world.mc.toggledMidAnimation, 0)
    end)

    it("cancel() before it starts: no callback, Mission Control untouched", function()
        local world, Spaces, screen = setup()
        local r = switch(Spaces, 2, { screen = screen })
        r.handle.cancel()
        world:advance(2)
        eq(r.calls, nil)
        eq(world.mc.opens, 0)
        eq(world:runningTimers(), 0)
    end)

    it("cancel() after opening Mission Control: finishes the click, drops the callback", function()
        local world, Spaces, screen = setup()
        local r = switch(Spaces, 2, { screen = screen })
        world:advance(0.1)
        eq(world.mc.opens, 1)
        r.handle.cancel()
        truthy(Spaces.busy(), "still busy until Mission Control has gone")
        world:advance(2)
        eq(r.calls, nil)
        falsy(world.mc.windows, "Mission Control was not left open")
        falsy(Spaces.busy())
        eq(world:runningTimers(), 0)
    end)
end)

describe("shared/spaces.lua copies", function()
    for _, spoon in ipairs({ "WindowCycle", "WindowManager" }) do
        it(spoon .. ".spoon/spaces.lua matches shared/spaces.lua (run scripts/sync-shared.sh)", function()
            truthy(read(ROOT .. "/Spoons/" .. spoon .. ".spoon/spaces.lua") == read(ROOT .. "/shared/spaces.lua"),
                spoon .. ".spoon/spaces.lua is out of date")
        end)
    end
end)
