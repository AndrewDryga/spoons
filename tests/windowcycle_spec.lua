-- WindowCycle: F18/F19 window cycling with Space hops at the ends.

local mock = require("mock_hs")

local SCREEN = { x = 0, y = 0, w = 3840, h = 1620 }

-- Three windows left-to-right on Space 1; optionally two more on Space 2.
local function setup(opts)
    opts = opts or {}
    local world = mock.new()
    local spaces = opts.twoSpaces and { 1, 2 } or { 1 }
    local screen = world:addScreen{ name = "Main", frame = SCREEN, spaces = spaces }
    local wins = {}
    for i = 1, (opts.count or 3) do
        local app = world:addApp{ name = "App" .. i }
        wins[i] = world:addWindow{ app = app, title = "w" .. i, space = 1,
            frame = { x = (i - 1) * 1000, y = 30, w = 900, h = 800 } }
    end
    if opts.twoSpaces then
        for i = 1, 2 do
            local app = world:addApp{ name = "Other" .. i }
            wins["s2_" .. i] = world:addWindow{ app = app, title = "o" .. i, space = 2,
                frame = { x = (i - 1) * 1000, y = 30, w = 900, h = 800 } }
        end
    end
    world.focused = wins[1]
    local spoon = loadSpoon("WindowCycle")
    for k, v in pairs(opts.config or {}) do spoon[k] = v end
    spoon:bindHotkeys({ prev = { { "" }, "f18" }, next = { { "" }, "f19" } }):start()
    return world, spoon, wins, screen
end

local function nextWin(world) world:press("f19"); world:advance(0.1) end
local function prevWin(world) world:press("f18"); world:advance(0.1) end

describe("WindowCycle", function()
    it("cycles forward through windows in column order", function()
        local world, _, wins = setup()
        nextWin(world)
        eq(world.focused, wins[2])
        nextWin(world)
        eq(world.focused, wins[3])
    end)

    it("cycles backward", function()
        local world, _, wins = setup()
        world.focused = wins[3]
        prevWin(world)
        eq(world.focused, wins[2])
    end)

    it("wraps within a single Space", function()
        local world, _, wins = setup()
        world.focused = wins[3]
        nextWin(world)
        eq(world.focused, wins[1])
        prevWin(world)
        eq(world.focused, wins[3])
    end)

    it("includes the visible tab of a natively tabbed app", function()
        local world, _, wins = setup()
        local ghostty = world:addApp{ name = "Ghostty" }
        world:addWindow{ app = ghostty, title = "hidden tab", inactiveTab = true, space = 1,
            frame = { x = 500, y = 30, w = 400, h = 400 } }
        local visible = world:addWindow{ app = ghostty, title = "visible tab", space = 1,
            frame = { x = 500, y = 30, w = 400, h = 400 } }
        world.filterWindows = { wins[1], wins[2], wins[3] } -- stale filter
        nextWin(world)
        eq(world.focused, visible)
    end)

    it("throttles key auto-repeat (leading edge)", function()
        local world, _, wins = setup()
        world:press("f19")
        world:press("f19") -- within debounceMs: ignored
        eq(world.focused, wins[2])
        world:advance(0.1)
        world:press("f19")
        eq(world.focused, wins[3])
    end)

    it("hops to the next Space past the last window and focuses its first window", function()
        local world, _, wins = setup({ twoSpaces = true })
        world.focused = wins[3]
        world:press("f19")
        world:advance(1.5)
        eq(hs.spaces.activeSpaceOnScreen(), 2)
        eq(world.focused, wins.s2_1)
        eq(world.mc.opens, 1, "switched through Mission Control")
        eq(world.gotoCalls, nil, "without the blocking hs.spaces.gotoSpace")
    end)

    it("hops to the previous Space before the first window and focuses its last window", function()
        local world, _, wins = setup({ twoSpaces = true })
        world.focused = wins[1]
        world:press("f18")
        world:advance(1.5)
        eq(hs.spaces.activeSpaceOnScreen(), 2) -- wraps from Space 1 to the last Space
        eq(world.focused, wins.s2_2)
    end)

    it("returns from the keypress before the hop does any Mission Control work", function()
        local world, _, wins = setup({ twoSpaces = true })
        world.focused = wins[3]
        world:press("f19")
        eq(world.mc.opens, 0)
        eq(hs.spaces.activeSpaceOnScreen(), 1)
    end)

    it("ignores presses while a hop is switching", function()
        local world, _, wins = setup({ twoSpaces = true })
        world.focused = wins[3]
        world:press("f19")
        world:advance(0.2) -- past the throttle; Mission Control is opening
        world:press("f19")
        world:advance(0.3) -- clicked; Mission Control is closing onto Space 2
        world:press("f19")
        world:advance(1.5)
        eq(world.mc.opens, 1)
        eq(world.focused, wins.s2_1)
    end)

    it("uses hs.spaces.gotoSpace when fastSpaceSwitch = false", function()
        local world, _, wins = setup({ twoSpaces = true, config = { fastSpaceSwitch = false } })
        world.focused = wins[3]
        world:press("f19")
        world:advance(1)
        eq(world.gotoCalls, 1)
        eq(world.mc.opens, 0)
        eq(world.focused, wins.s2_1)
    end)

    it("passes missionControlSettle to the switch", function()
        local world, _, wins = setup({ twoSpaces = true, config = { missionControlSettle = 0.5 } })
        world.focused = wins[3]
        world:press("f19")
        world:advance(2)
        truthy(math.abs(world.mc.lastClickAfter - 0.5) < 0.03, "clicked after " .. tostring(world.mc.lastClickAfter))
        eq(world.focused, wins.s2_1)
    end)

    it("hops away from an empty Space", function()
        local world = mock.new()
        world:addScreen{ name = "Main", frame = SCREEN, spaces = { 1, 2 } }
        local app = world:addApp{ name = "Only" }
        local w = world:addWindow{ app = app, title = "w", space = 2, frame = { x = 0, y = 30, w = 500, h = 500 } }
        loadSpoon("WindowCycle"):bindHotkeys({ prev = { {}, "f18" }, next = { {}, "f19" } }):start()
        world:press("f19")
        world:advance(1.5)
        eq(world.focused, w)
    end)

    it("stop() cancels a pending hop and deletes hotkeys", function()
        local world, spoon, wins = setup({ twoSpaces = true })
        world.focused = wins[3]
        world:press("f19")
        spoon:stop()
        eq(world:runningTimers(), 0)
        eq(world.mc.opens, 0, "the switch never started")
        for _, hk in ipairs(world.hotkeys) do truthy(hk.deleted) end
    end)

    it("stop() mid-switch lets Mission Control finish but focuses nothing", function()
        local world, spoon, wins = setup({ twoSpaces = true })
        world.focused = wins[3]
        world:press("f19")
        world:advance(0.1) -- Mission Control is open
        spoon:stop()
        world:advance(2)
        falsy(world.mc.windows, "Mission Control was not left open")
        eq(world.focused, wins[3], "no window focused after stop()")
        eq(world:runningTimers(), 0)
    end)

    it("makes at most ~2 AX calls per window per press", function()
        local world, _, wins = setup({ count = 12 })
        world.ax = 0
        world:press("f19")
        eq(world.focused, wins[2])
        -- isStandard + frame per window, plus frontmost lookups and the focus/raise
        truthy(world.ax <= 12 * 2 + 6, world.ax .. " AX calls for 12 windows")
    end)
end)

describe("WindowCycle:cycleNext()/cyclePrev()", function()
    it("cycle like the hotkeys, without the throttle (documented API)", function()
        local world, spoon, wins = setup()
        eq(spoon:cycleNext(), spoon)
        spoon:cycleNext()
        eq(world.focused, wins[3])
        spoon:cyclePrev()
        eq(world.focused, wins[2])
    end)

    it("are no-ops before start()", function()
        local world = mock.new()
        world:addScreen{ name = "Main", frame = SCREEN }
        local app = world:addApp{ name = "A" }
        local w = world:addWindow{ app = app, title = "w", frame = { x = 0, y = 30, w = 500, h = 500 } }
        world.focused = w
        loadSpoon("WindowCycle"):cycleNext()
        eq(w.focusCount, 0)
    end)
end)
