-- ShowKeyPresses: keystroke overlay pills.

local mock = require("mock_hs")

local function setup(cfg)
    local world = mock.new()
    world:addScreen{ name = "Main", frame = { x = 0, y = 0, w = 1600, h = 1000 } }
    local app = world:addApp{ name = "Zed" }
    world.focused = world:addWindow{ app = app, title = "w", frame = { x = 0, y = 30, w = 800, h = 600 } }
    local spoon = loadSpoon("ShowKeyPresses")
    spoon:start(cfg)
    return world, spoon
end

-- Main (non-shadow) text of each pill, joined.
local function shown(world)
    local canvas = world:liveCanvases()[1]
    if not canvas or not canvas.visible then return "" end
    local out = {}
    for _, e in ipairs(canvas.elements) do
        if e.type == "text" and e.textColor ~= canvas.elements[1].textShadowColor
            and e.textColor and e.textColor.alpha ~= 0.3 then
            out[#out + 1] = e.text
        end
    end
    return table.concat(out, " ")
end

describe("ShowKeyPresses", function()
    it("shows typed keys as pills", function()
        local world = setup()
        world:key{ key = "a" }
        world:key{ key = "b" }
        eq(shown(world), "A B")
    end)

    it("shows modifier combos with glyphs in ctrl/alt/shift/cmd order", function()
        local world = setup()
        world:key{ key = "k", flags = { cmd = true, shift = true } }
        eq(shown(world), "⇧ ⌘ K")
    end)

    it("aggregates repeated presses into ×N", function()
        local world = setup()
        world:key{ key = "a" }
        world:advance(0.1)
        world:key{ key = "a" }
        world:advance(0.1)
        world:key{ key = "a" }
        eq(shown(world), "A  ×3")
    end)

    it("hides held-key auto-repeat entirely (no ×N bump every 0.2s)", function()
        local world = setup()
        world:key{ key = "a" }
        for _ = 1, 20 do
            world:advance(0.05)
            world:key{ key = "a", autorepeat = true }
        end
        eq(shown(world), "A")
    end)

    it("keeps at most maxPills pills", function()
        local world = setup({ maxPills = 2 })
        world:key{ key = "a" }
        world:key{ key = "b" }
        world:key{ key = "c" }
        eq(shown(world), "B C")
    end)

    it("shows only shortcuts and special keys when showText is false", function()
        local world = setup({ showText = false })
        world:key{ key = "a" }
        eq(shown(world), "")
        world:key{ key = "return", chars = "\r" }
        world:key{ key = "c", flags = { cmd = true } }
        eq(shown(world), "⏎ ⌘ C")
    end)

    it("ignores keys while a blacklisted app is frontmost", function()
        local world = setup()
        world.frontApp = world:addApp{ name = "1Password" }
        world:key{ key = "a" }
        eq(shown(world), "")
    end)

    it("never consumes keystrokes", function()
        local world = setup()
        eq(world:key{ key = "a" }, false)
        eq(world:key{ key = "a", type = hs.eventtap.event.types.keyUp }, false)
    end)

    it("hides the strip after streamTTL", function()
        local world = setup({ fadeOutDuration = 0 })
        world:key{ key = "a" }
        world:advance(2.1)
        eq(shown(world), "")
    end)

    it("caches text measurement across redraws", function()
        local world = setup()
        world:key{ key = "a" }
        world:advance(0.5)
        local before = world.textMeasures
        world:key{ key = "b" } -- redraw: "A" is cached, only "B" is new
        eq(world.textMeasures - before, 1)
    end)

    it("stop() cancels pending hide/fade timers and removes the canvas", function()
        local world, spoon = setup()
        world:key{ key = "a" }
        spoon:stop()
        eq(world:runningTimers(), 0)
        eq(#world:liveCanvases(), 0)
        for _, tap in ipairs(world.taps) do falsy(tap.running) end
    end)

    it("start() twice leaves a single running tap", function()
        local world, spoon = setup()
        spoon:start()
        local running = 0
        for _, tap in ipairs(world.taps) do if tap.running then running = running + 1 end end
        eq(running, 1)
    end)
end)

describe("ShowKeyPresses hotkey toggle", function()
    local function bare()
        local world = mock.new()
        world:addScreen{ name = "Main", frame = { x = 0, y = 0, w = 1600, h = 1000 } }
        local app = world:addApp{ name = "Zed" }
        world.focused = world:addWindow{ app = app, title = "w", frame = { x = 0, y = 30, w = 800, h = 600 } }
        local spoon = loadSpoon("ShowKeyPresses")
        spoon:configure({ maxPills = 2 }):bindHotkeys({ toggle = { { "ctrl", "alt", "cmd" }, "k" } })
        return world, spoon
    end

    it("configure() doesn't start the overlay", function()
        local world, spoon = bare()
        falsy(spoon:isRunning())
        eq(#world.taps, 0)
        eq(spoon.cfg.maxPills, 2)
    end)

    it("the hotkey turns it on and off, with an alert each time", function()
        local world, spoon = bare()
        world:press("k")
        truthy(spoon:isRunning())
        eq(world.alerts[#world.alerts], "Key overlay on")
        world:key{ key = "a" }
        eq(#world:liveCanvases(), 1)
        world:press("k")
        falsy(spoon:isRunning())
        eq(world.alerts[#world.alerts], "Key overlay off")
        eq(#world:liveCanvases(), 0)
        eq(world:runningTimers(), 0)
    end)

    it("rebinding replaces the old hotkey", function()
        local world, spoon = bare()
        spoon:bindHotkeys({ toggle = { { "ctrl" }, "j" } })
        local live = 0
        for _, hk in ipairs(world.hotkeys) do if not hk.deleted then live = live + 1 end end
        eq(live, 1)
    end)
end)
