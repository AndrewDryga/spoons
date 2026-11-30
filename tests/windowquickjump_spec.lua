-- WindowQuickJump: badge overlay + key capture.

local mock = require("mock_hs")

local SCREEN = { x = 0, y = 0, w = 3840, h = 1620 }

local function setup(opts)
    opts = opts or {}
    local world = mock.new()
    local screen = world:addScreen{ name = "Main", frame = SCREEN }
    local wins = {}
    local n = opts.windows or 4
    for i = 1, n do
        local app = world:addApp{ name = "App" .. i }
        wins[i] = world:addWindow{ app = app, title = opts.title or ("win " .. i),
            frame = { x = (i - 1) * 300, y = 30, w = 280, h = 400 } }
    end
    world.focused = wins[1]
    local spoon = loadSpoon("WindowQuickJump")
    for k, v in pairs(opts.config or {}) do spoon[k] = v end
    spoon:bindHotkeys({ toggle = { { "" }, "f20" } }):start()
    return world, spoon, wins, screen
end

local function badgeTexts(world)
    local out = {}
    for _, c in ipairs(world:liveCanvases()) do
        out[#out + 1] = c.elements[3].text .. "=" .. c.elements[4].text
    end
    return table.concat(out, " | ")
end

describe("WindowQuickJump", function()
    it("badges every window on the focused screen in column order", function()
        local world = setup()
        world:press("f20")
        eq(badgeTexts(world), "1=App1: win 1 | 2=App2: win 2 | 3=App3: win 3 | 4=App4: win 4")
    end)

    it("binds with no modifiers when given { '' }", function()
        local world = setup()
        eq(#world.hotkeys, 1)
        eq(#world.hotkeys[1].mods, 0)
        eq(world.hotkeys[1].key, "f20")
    end)

    it("highlights the focused window's badge", function()
        local world = setup()
        world:press("f20")
        local canvases = world:liveCanvases()
        eq(canvases[1].elements[1].fillColor.red, 0.18, "focused pill uses the active color")
        eq(canvases[2].elements[1].fillColor.red, 0.13, "other pills use the normal color")
    end)

    it("focuses the window for the pressed badge key and consumes the key", function()
        local world, _, wins = setup()
        world:press("f20")
        eq(world:key{ key = "3" }, true)
        eq(wins[3].focusCount, 1)
        eq(#world:liveCanvases(), 0)
    end)

    it("uses letters after 9, case-insensitively", function()
        local world, _, wins = setup({ windows = 11 })
        world:press("f20")
        contains(badgeTexts(world), "A=App10: win 10")
        contains(badgeTexts(world), "B=App11: win 11")
        world:key{ key = "b", chars = "B" }
        eq(wins[11].focusCount, 1)
    end)

    it("caps the number of badges at maxWindows", function()
        local world = setup({ windows = 6, config = { maxWindows = 3 } })
        world:press("f20")
        eq(#world:liveCanvases(), 3)
    end)

    it("closes on Escape and consumes it", function()
        local world = setup()
        world:press("f20")
        eq(world:key{ key = "escape", chars = "\27" }, true)
        eq(#world:liveCanvases(), 0)
    end)

    it("closes on any other printable key and lets it through", function()
        local world, _, wins = setup()
        world:press("f20")
        eq(world:key{ key = "q" }, false)
        eq(#world:liveCanvases(), 0)
        for _, w in ipairs(wins) do eq(w.focusCount, 0) end
    end)

    it("stays open for modifier-only events", function()
        local world = setup()
        world:press("f20")
        eq(world:key{ type = hs.eventtap.event.types.keyDown, code = 55, chars = "" }, false)
        eq(#world:liveCanvases(), 4)
    end)

    -- The mock delivers keys to event taps before hotkeys (as remappers like Hyperkey
    -- imply for real input). Couldn't be confirmed live: Hammerspoon's synthetic
    -- keystrokes don't trigger its own hotkeys. The fix is harmless if taps never see it.
    it("closes when the toggle key is pressed again (does not reopen)", function()
        local world = setup()
        world:press("f20")
        world:key{ key = "f20", chars = "\u{F717}" }
        eq(#world:liveCanvases(), 0, "overlay should be closed")
        eq(world:runningTimers(), 0, "no dismiss/retry timers left behind")
    end)

    it("auto-dismisses after 5 seconds", function()
        local world = setup()
        world:press("f20")
        world:advance(4.9)
        eq(#world:liveCanvases(), 4)
        world:advance(0.2)
        eq(#world:liveCanvases(), 0)
    end)

    it("retries once when no windows are found yet", function()
        local world = setup({ windows = 0 })
        world:press("f20")
        eq(#world:liveCanvases(), 0)
        local app = world:addApp{ name = "Late" }
        world:addWindow{ app = app, title = "arrived", frame = { x = 0, y = 30, w = 400, h = 300 } }
        world:advance(0.2)
        eq(badgeTexts(world), "1=Late: arrived")
    end)

    it("gives up quietly after the retry finds nothing", function()
        local world = setup({ windows = 0 })
        world:press("f20")
        world:advance(1)
        eq(#world:liveCanvases(), 0)
        eq(#world.taps == 0 or not world.taps[#world.taps].running, true)
    end)

    it("keeps badges for stacked windows from overlapping", function()
        local world = mock.new()
        world:addScreen{ name = "Main", frame = SCREEN }
        local app = world:addApp{ name = "Stack" }
        for i = 1, 3 do
            world:addWindow{ app = app, title = "w" .. i, frame = { x = 0, y = 30, w = 800, h = 600 } }
        end
        loadSpoon("WindowQuickJump"):bindHotkeys({ toggle = { {}, "f20" } }):start()
        world:press("f20")
        local c = world:liveCanvases()
        eq(#c, 3)
        for i = 2, 3 do
            truthy(c[i]._frame.y >= c[i - 1]._frame.y + c[i - 1]._frame.h, "badge " .. i .. " overlaps")
        end
    end)

    it("truncates long non-ASCII titles on character boundaries", function()
        local title = string.rep("Увійти або створити обліковий запис ", 6)
        local world = setup({ windows = 1, title = title })
        world:press("f20")
        local shown = world:liveCanvases()[1].elements[4].text
        truthy(utf8.len(shown), "truncated title is not valid UTF-8: " .. shown)
        truthy(#shown < #title, "title was not truncated")
        eq(shown:sub(-3), "…")
        eq(world.invalidUtf8, nil, "measured an invalid UTF-8 string")
    end)

    it("makes at most ~3 AX calls per window for a full overlay pass", function()
        local world = setup({ windows = 12 })
        world.ax = 0
        world:press("f20")
        eq(#world:liveCanvases(), 12)
        -- per window: isStandard + frame + title; plus a constant for the
        -- frontmost/focused-window lookups
        truthy(world.ax <= 12 * 3 + 4, world.ax .. " AX calls for 12 windows")
    end)

    it("stop() removes the overlay, tap, timers and hotkey", function()
        local world, spoon = setup()
        world:press("f20")
        spoon:stop()
        eq(#world:liveCanvases(), 0)
        eq(world:runningTimers(), 0)
        truthy(world.hotkeys[1].deleted)
        for _, tap in ipairs(world.taps) do falsy(tap.running) end
    end)

    it("start() twice re-binds cleanly", function()
        local world, spoon = setup()
        spoon:start()
        local live = 0
        for _, hk in ipairs(world.hotkeys) do if not hk.deleted then live = live + 1 end end
        eq(live, 1)
    end)
end)

describe("WindowQuickJump toggle key with modifiers", function()
    it("does not treat the bare letter of a ⌘⌥J toggle as the toggle", function()
        local world = mock.new()
        world:addScreen{ name = "Main", frame = SCREEN }
        local wins = {}
        for i = 1, 19 do
            local app = world:addApp{ name = "A" .. i }
            wins[i] = world:addWindow{ app = app, title = "w", frame = { x = i * 150, y = 30, w = 140, h = 300 } }
        end
        loadSpoon("WindowQuickJump"):bindHotkeys({ toggle = { { "cmd", "alt" }, "j" } }):start()
        world:press("j")
        eq(#world:liveCanvases(), 19)
        world:key{ key = "j" } -- plain J = badge 19
        eq(wins[19].focusCount, 1)
    end)

    it("closes on ⌘⌥J while open", function()
        local world = mock.new()
        world:addScreen{ name = "Main", frame = SCREEN }
        local app = world:addApp{ name = "A" }
        world:addWindow{ app = app, title = "w", frame = { x = 0, y = 30, w = 300, h = 300 } }
        loadSpoon("WindowQuickJump"):bindHotkeys({ toggle = { { "⌘", "option" }, "j" } }):start()
        world:press("j")
        eq(world:key{ key = "j", flags = { cmd = true, alt = true } }, true)
        eq(#world:liveCanvases(), 0)
    end)
end)

describe("WindowQuickJump:toggle()", function()
    it("shows and hides the overlay (documented API)", function()
        local world, spoon = setup()
        eq(spoon:toggle(), spoon)
        eq(#world:liveCanvases(), 4)
        spoon:toggle()
        eq(#world:liveCanvases(), 0)
    end)

    it("is a no-op before start()", function()
        local world = mock.new()
        world:addScreen{ name = "Main", frame = SCREEN }
        local spoon = loadSpoon("WindowQuickJump")
        spoon:toggle()
        eq(#world:liveCanvases(), 0)
    end)
end)
