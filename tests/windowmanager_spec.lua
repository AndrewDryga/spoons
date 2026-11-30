-- WindowManager: smoke tests for setup/teardown, profile selection and config
-- validation. (Layout application itself hops Spaces and is verified live.)

local mock = require("mock_hs")

local function profile(layoutNames)
    local layouts = {}
    for i, name in ipairs(layoutNames) do
        layouts[i] = {
            name = name,
            hotkey = { mods = { "ctrl", "alt" }, key = tostring(i) },
            space_layouts = { [1] = { Left = { "dev.zed.Zed" } } },
        }
    end
    return {
        tiles = { Left = { anchor = "left", wPct = 0.5, hPct = 1.0 } },
        layouts = layouts,
    }
end

-- WindowManager logs through print(); keep the test output readable.
print = function() end -- luacheck: ignore 121

local function setup(screens, config)
    local world = mock.new()
    for _, s in ipairs(screens) do world:addScreen(s) end
    world:addApp{ name = "Zed", bundleID = "dev.zed.Zed" }
    local spoon = loadSpoon("WindowManager")
    spoon:configure(config):start()
    return world, spoon
end

local function liveHotkeys(world)
    local out = {}
    for _, hk in ipairs(world.hotkeys) do
        if not hk.deleted then out[#out + 1] = hk.key end
    end
    return out
end

describe("WindowManager", function()
    it("binds the target profile's layout hotkeys and arms the startup auto-apply", function()
        local world = setup({ { name = "LG", frame = { x = 0, y = 0, w = 3840, h = 1620 } } },
            { notifications = false, startup_delay = 0.2, profiles = { LG = profile({ "Code", "Write" }) } })
        eq(#liveHotkeys(world), 2)
        eq(world:runningTimers(), 1, "startup auto-apply timer")
    end)

    it("prefers an external monitor's profile over defaultScreenName", function()
        local world = setup({
            { name = "Built-in Retina Display", frame = { x = 0, y = 0, w = 1512, h = 982 } },
            { name = "LG", frame = { x = 1512, y = 0, w = 3840, h = 1620 } },
        }, {
            notifications = false,
            defaultScreenName = "Built-in Retina Display",
            profiles = { ["Built-in Retina Display"] = profile({ "Laptop" }), LG = profile({ "Code", "Write" }) },
        })
        eq(#liveHotkeys(world), 2, "LG profile (2 layouts) should win")
    end)

    it("falls back to defaultScreenName when no other screen has a profile", function()
        local world = setup({
            { name = "Built-in Retina Display", frame = { x = 0, y = 0, w = 1512, h = 982 } },
            { name = "Projector", frame = { x = 1512, y = 0, w = 1920, h = 1080 } },
        }, {
            notifications = false,
            defaultScreenName = "Built-in Retina Display",
            profiles = { ["Built-in Retina Display"] = profile({ "Laptop" }) },
        })
        eq(#liveHotkeys(world), 1)
    end)

    it("binds nothing when no screen has a profile", function()
        local world = setup({ { name = "Projector", frame = { x = 0, y = 0, w = 1920, h = 1080 } } },
            { notifications = false, profiles = { LG = profile({ "Code" }) } })
        eq(#liveHotkeys(world), 0)
        eq(world:runningTimers(), 0)
    end)

    it("alerts once about a configured app that is not installed, with a suggestion", function()
        local world = mock.new()
        world:addScreen{ name = "LG", frame = { x = 0, y = 0, w = 3840, h = 1620 } }
        world.executeResult = "/Applications/ChatGPT.app\n"
        world.bundleInfo = { ["/Applications/ChatGPT.app"] = { CFBundleIdentifier = "com.openai.codex" } }
        world:addApp{ name = "Zed", bundleID = "dev.zed.Zed" }
        local p = profile({ "Code" })
        p.layouts[1].space_layouts[1].Right = { "com.openai.chat" }
        p.layouts[1].focusApp = "com.openai.chat"
        loadSpoon("WindowManager"):configure({ notifications = false, profiles = { LG = p } }):start()
        eq(#world.alerts, 1, "reported once even though referenced twice")
        contains(world.alerts[1], "com.openai.chat")
        contains(world.alerts[1], "com.openai.codex")
        contains(world.lastExecute, "kMDItemCFBundleIdentifier == 'com.openai.*'")
    end)

    it("stop() removes hotkeys, watchers and the pending auto-apply", function()
        local world, spoon = setup({ { name = "LG", frame = { x = 0, y = 0, w = 3840, h = 1620 } } },
            { notifications = false, profiles = { LG = profile({ "Code" }) } })
        spoon:stop()
        eq(#liveHotkeys(world), 0)
        eq(world:runningTimers(), 0)
    end)

    it("stop() then start() rebinds the layout hotkeys", function()
        local world, spoon = setup({ { name = "LG", frame = { x = 0, y = 0, w = 3840, h = 1620 } } },
            { notifications = false, profiles = { LG = profile({ "Code", "Write" }) } })
        spoon:stop()
        spoon:start()
        eq(#liveHotkeys(world), 2)
    end)

    it("start() twice does not leak hotkeys", function()
        local world, spoon = setup({ { name = "LG", frame = { x = 0, y = 0, w = 3840, h = 1620 } } },
            { notifications = false, profiles = { LG = profile({ "Code", "Write" }) } })
        spoon:start()
        eq(#liveHotkeys(world), 2)
    end)
end)

describe("WindowManager grid tiles", function()
    local PHI = (1 + math.sqrt(5)) / 2
    local GRID = { columns = { 1, PHI, 1 }, rows = { PHI, 1 }, gap = { x = 4, y = 2 } }
    local TILES = {
        ["Top"] = { col = 2 },
        ["Top Left"] = { col = 1, row = 1 }, ["Bottom Left"] = { col = 1, row = 2 },
        ["Top Right"] = { col = 3, row = 1 }, ["Bottom Right"] = { col = 3, row = 2 },
    }
    local function frames(usable)
        local world = mock.new()
        world:addScreen{ name = "LG", frame = usable }
        world:addApp{ name = "Zed", bundleID = "dev.zed.Zed" }
        local spoon = loadSpoon("WindowManager")
        spoon:configure({ notifications = false, profiles = { LG = { grid = GRID, tiles = TILES,
            layouts = { { name = "Editor", hotkey = { mods = { "cmd" }, key = "1" },
                space_layouts = { [1] = { Top = { "dev.zed.Zed" } } } } } } } }):start()
        return spoon:tileFrames()
    end
    local function same(f, x, y, w, h, what)
        eq(f.x, x, what .. " x"); eq(f.y, y, what .. " y"); eq(f.w, w, what .. " w"); eq(f.h, h, what .. " h")
    end

    it("reproduces the hand-tuned LG pixels exactly on its 3840x1520 usable area", function()
        local f = frames({ x = 0, y = 25, w = 3840, h = 1520 })
        same(f["Top Left"], 0, 25, 1059, 938, "Top Left")
        same(f["Bottom Left"], 0, 965, 1059, 580, "Bottom Left")
        same(f["Top"], 1063, 25, 1714, 1520, "Top")
        same(f["Top Right"], 2781, 25, 1059, 938, "Top Right")
        same(f["Bottom Right"], 2781, 965, 1059, 580, "Bottom Right")
    end)

    it("adapts when the Dock takes space, keeping gaps exact and tiles flush", function()
        local f = frames({ x = 0, y = 25, w = 3840, h = 1451 }) -- Dock on this screen
        eq(f["Top Left"].y + f["Top Left"].h + 2, f["Bottom Left"].y, "2px row gap")
        eq(f["Bottom Left"].y + f["Bottom Left"].h, 25 + 1451, "bottom row is flush with the Dock")
        eq(f["Top"].h, 1451, "center column spans the usable height")
        truthy(math.abs(f["Top Left"].h / f["Bottom Left"].h - PHI) < 0.01, "rows keep the golden ratio")
    end)

    it("fills any width exactly, with the 4px column gaps", function()
        local f = frames({ x = 100, y = 0, w = 3437, h = 1400 })
        eq(f["Top Left"].x, 100)
        eq(f["Top Left"].x + f["Top Left"].w + 4, f["Top"].x)
        eq(f["Top"].x + f["Top"].w + 4, f["Top Right"].x)
        eq(f["Top Right"].x + f["Top Right"].w, 100 + 3437)
    end)
end)

describe("WindowManager with the real init.lua", function()
    it("loads the user's config and the LG grid matches the hand-tuned pixels", function()
        local world = mock.new()
        world:addScreen{ name = "LG ULTRAGEAR+", frame = { x = 0, y = 25, w = 3840, h = 1520 } }
        for name, bid in pairs({ Zed = "dev.zed.Zed", Ghostty = "com.mitchellh.ghostty", Chrome = "com.google.Chrome",
            Slack = "com.tinyspeck.slackmacgap", Dash = "com.kapeli.dashdoc", Music = "com.apple.Music" }) do
            world:addApp{ name = name, bundleID = bid }
        end
        dofile(ROOT .. "/init.lua")
        eq(#world.alerts, 0, "no config errors reported: " .. table.concat(world.alerts, "; "))
        falsy(spoon.ShowKeyPresses:isRunning(), "ShowKeyPresses is off until toggled")
        for _, hk in ipairs(world.hotkeys) do
            if hk.key == "k" and not hk.deleted then
                local mods = { table.unpack(hk.mods) }
                table.sort(mods)
                eq(table.concat(mods, "+"), "alt+cmd", "ShowKeyPresses toggles on ⌥⌘K")
            end
        end
        for _, tap in ipairs(world.taps) do falsy(tap.running, "no key tap running at startup") end
        local f = spoon.WindowManager:tileFrames()
        eq(f["Top"].x, 1063); eq(f["Top"].w, 1714); eq(f["Top"].h, 1520)
        eq(f["Top Left"].w, 1059); eq(f["Top Left"].h, 938)
        eq(f["Bottom Right"].y, 965); eq(f["Bottom Right"].h, 580)
        -- every layout hotkey of the LG profile is bound, plus the capture and spoon hotkeys
        local keys = {}
        for _, hk in ipairs(world.hotkeys) do if not hk.deleted then keys[#keys + 1] = hk.key end end
        table.sort(keys)
        eq(table.concat(keys, " "), "1 2 3 ; a f18 f19 f20 k m")
        for _, hk in ipairs(world.hotkeys) do
            if hk.key == ";" and not hk.deleted then
                local mods = { table.unpack(hk.mods) }
                table.sort(mods)
                eq(table.concat(mods, "+"), "alt+cmd", "capture is on ⌥⌘;")
            end
        end
    end)
end)

describe("WindowManager:captureLayout()", function()
    local PHI = (1 + math.sqrt(5)) / 2
    local function setupCapture()
        local world = mock.new()
        world:addScreen{ name = "LG", frame = { x = 0, y = 25, w = 3840, h = 1520 }, spaces = { 1, 2, 3 } }
        local apps = {}
        for name, bid in pairs({ Zed = "dev.zed.Zed", Slack = "com.tinyspeck.slackmacgap", Ghostty = "com.mitchellh.ghostty",
            Chrome = "com.google.Chrome", Music = "com.apple.Music", Notes = "com.apple.Notes" }) do
            apps[name] = world:addApp{ name = name, bundleID = bid }
        end
        local function win(app, x, y, w, h) return world:addWindow{ app = apps[app], title = app, space = 1, frame = { x = x, y = y, w = w, h = h } } end
        win("Music", 2781, 965, 1059, 580)
        win("Ghostty", 0, 965, 1059, 580)
        win("Slack", 0, 25, 1059, 938)
        win("Notes", 1500, 400, 768, 608) -- fills no tile
        world.focused = win("Zed", 1063, 25, 1714, 1520)
        world.spaceTypes = { [2] = "fullscreen", [3] = "fullscreen" }
        world.chrome = world:addWindow{ app = apps.Chrome, title = "Chrome", space = 2, frame = { x = 0, y = 0, w = 3840, h = 1620 } }
        local spoon = loadSpoon("WindowManager")
        spoon:configure({ notifications = false, profiles = { LG = {
            grid = { columns = { 1, PHI, 1 }, rows = { PHI, 1 }, gap = { x = 4, y = 2 } },
            tiles = { ["Top"] = { col = 2 }, ["Top Left"] = { col = 1, row = 1 }, ["Bottom Left"] = { col = 1, row = 2 },
                ["Top Right"] = { col = 3, row = 1 }, ["Bottom Right"] = { col = 3, row = 2 } },
            layouts = { { name = "Editor", hotkey = { mods = { "cmd" }, key = "1" }, space_layouts = { [1] = { Top = { "dev.zed.Zed" } } } } },
        } } }):start()
        return world, spoon
    end

    it("maps windows to tiles, focuses the frontmost app and suggests a free hotkey", function()
        local _, spoon = setupCapture()
        local layout = spoon:captureLayout()
        local tiles = layout.space_layouts[1]
        eq(tiles["Top"][1], "dev.zed.Zed")
        eq(tiles["Top Left"][1], "com.tinyspeck.slackmacgap")
        eq(tiles["Bottom Left"][1], "com.mitchellh.ghostty")
        eq(tiles["Bottom Right"][1], "com.apple.Music")
        eq(layout.focusApp, "dev.zed.Zed")
        eq(layout.hotkey.key, "2", "⌘1 is taken")
    end)

    it("leaves windows that fill no tile out, listed commented out with a proposed tile", function()
        local _, spoon = setupCapture()
        local layout, text = spoon:captureLayout()
        eq(layout.space_layouts[1]["Captured 1"], nil, "not part of the layout")
        contains(text, '            -- ["Captured 1"]   = { "com.apple.Notes" }, -- Notes')
        contains(text, '-- ["Captured 1"] = { xPct = 0.391, yPct = 0.247, wPct = 0.2, hPct = 0.4 }, -- Notes')
    end)

    it("maps an app to the tile any of its windows fills, even with a stray window in front", function()
        local world, spoon = setupCapture()
        local chrome = hs.application.get("com.google.Chrome")
        world:addWindow{ app = chrome, title = "tiled", space = 1, frame = { x = 2781, y = 25, w = 1059, h = 942 } }
        world.focused = world:addWindow{ app = chrome, title = "stray", space = 1, frame = { x = 2350, y = 25, w = 1490, h = 942 } }
        local layout, text = spoon:captureLayout()
        eq(layout.space_layouts[1]["Top Right"][1], "com.google.Chrome")
        falsy(text:find("Google Chrome%s*$"), "Chrome isn't listed as unplaced")
        eq(layout.focusApp, "com.google.Chrome")
    end)

    it("numbers proposed tiles in screen order and never focuses an unplaced app", function()
        local world, spoon = setupCapture()
        local hex = world:addApp{ name = "Hex", bundleID = "anomaly.hex" }
        -- Hex floats in front, left of Notes
        world.focused = world:addWindow{ app = hex, title = "Hex", space = 1, frame = { x = 1430, y = 217, w = 980, h = 760 } }
        local layout, text = spoon:captureLayout()
        contains(text, '-- ["Captured 1"]   = { "anomaly.hex" }, -- Hex')
        contains(text, '-- ["Captured 2"]   = { "com.apple.Notes" }, -- Notes')
        eq(layout.focusApp, "dev.zed.Zed", "the frontmost app that is part of the layout")
    end)

    it("lists fullscreen Spaces in order from the Space cache, without hopping", function()
        local world, spoon = setupCapture()
        -- Visit fullscreen Space 2 with Chrome frontmost: the Space watcher caches it.
        local zed = world.focused
        hs.spaces.gotoSpace(2)
        world.focused = world.chrome
        for _, watcher in ipairs(world.watchers) do if watcher.isRunning then watcher.fn() end end
        hs.spaces.gotoSpace(1)
        world.focused = zed
        hs.spaces.gotoSpace = function() error("capture must not hop Spaces") end
        local layout, text = spoon:captureLayout()
        eq(layout.space_layouts[2][1], "com.google.Chrome")
        contains(text, '[2] = { "com.google.Chrome" }, -- Chrome (fullscreen)')
        eq(layout.space_layouts[3], nil, "an unscanned fullscreen Space is not guessed")
        contains(text, "-- [3] = { ... }, -- fullscreen Space not scanned yet")
    end)

    it("produces Lua that loads back into the same layout", function()
        local _, spoon = setupCapture()
        local layout, text = spoon:captureLayout()
        local body = text:match("(%b{})")
        local loaded = assert(load("return " .. body))()
        eq(loaded.name, layout.name)
        eq(loaded.focusApp, layout.focusApp)
        eq(loaded.space_layouts[1]["Top"][1], "dev.zed.Zed")
        eq(loaded.space_layouts[1]["Captured 1"], nil, "commented-out lines stay out")
    end)

    it("copies to the clipboard and alerts with a summary", function()
        local world, spoon = setupCapture()
        local _, text = spoon:captureLayout()
        eq(world.clipboard, text)
        contains(world.alerts[#world.alerts], "Layout captured: 4 apps (1 not in a tile, left commented out)")
    end)

    it("binds the capture hotkey and replaces it on rebind", function()
        local world, spoon = setupCapture()
        spoon:bindHotkeys({ capture = { { "ctrl", "alt", "cmd" }, "l" } })
        spoon:bindHotkeys({ capture = { { "ctrl", "alt", "cmd" }, "l" } })
        local live = 0
        for _, hk in ipairs(world.hotkeys) do if hk.key == "l" and not hk.deleted then live = live + 1 end end
        eq(live, 1)
        world:press("l")
        truthy(world.clipboard and world.clipboard:find("Captured by WindowManager", 1, true))
    end)
end)

describe("WindowManager fullscreen layouts (macOS model)", function()
    -- Laptop-style profile: tiles on Space 1, then Chrome / Zed / Ghostty each in
    -- their own fullscreen Space, created in that order.
    local BIDS = { Chrome = "com.google.Chrome", Zed = "dev.zed.Zed", Ghostty = "com.mitchellh.ghostty",
        Slack = "com.tinyspeck.slackmacgap" }
    local LAPTOP = {
        name = "Laptop", hotkey = { mods = { "cmd" }, key = "1" }, focusApp = BIDS.Zed,
        space_layouts = {
            [1] = { ["Left"] = { BIDS.Slack } },
            [2] = { BIDS.Chrome }, [3] = { BIDS.Zed }, [4] = { BIDS.Ghostty },
        },
    }
    local TILING_ONLY = {
        name = "Tiles", hotkey = { mods = { "cmd" }, key = "2" },
        space_layouts = { [1] = { ["Left"] = { BIDS.Slack } } },
    }

    local function scenario(opts)
        opts = opts or {}
        local world = mock.new()
        world:addScreen{ name = "Built-in", frame = { x = 0, y = 25, w = 1512, h = 957 }, spaces = { 1 } }
        world.axActiveSpacesOnly = true          -- AX only sees windows on active Spaces
        world.strictFullscreenFocus = true       -- fullscreen needs the window frontmost
        world.macosRefocusDelay = opts.refocus or 0.05
        world.fullscreenAnimation = 0.5
        local wins = {}
        for name, bid in pairs(BIDS) do
            local app = world:addApp{ name = name, bundleID = bid }
            wins[name] = world:addWindow{ app = app, title = name, space = 1, frame = { x = 50, y = 60, w = 800, h = 600 } }
        end
        wins.Slack:focus() -- the user's last window on Space 1 (macOS returns to it)
        local spoon = loadSpoon(opts.spoon or "WindowManager")
        spoon:configure({ notifications = false, debug = true, startup_delay = 1000,
            fast_space_switch = opts.fast_space_switch, profiles = { ["Built-in"] = {
            tiles = { ["Left"] = { anchor = "left", wPct = 0.5, hPct = 1 } },
            layouts = { LAPTOP, TILING_ONLY },
        } } }):start()
        -- capture log lines with their (virtual) time
        world.log = {}
        print = function(...) world.log[#world.log + 1] = { t = world.clock, line = table.concat({ ... }, " ") } end
        return world, spoon, wins
    end

    local function when(world, needle)
        for _, entry in ipairs(world.log) do
            if entry.line:find(needle, 1, true) then return entry.t end
        end
    end

    local function fullscreenOrder(world, wins)
        local spaces = world.spacesByScreen[world.screens[1]:getUUID()]
        local order = {}
        for _, sid in ipairs(spaces) do
            for name, w in pairs(wins) do
                if w.space == sid and w.fullscreen then order[#order + 1] = name end
            end
        end
        return table.concat(order, " ")
    end

    it("creates the fullscreen Spaces in order and lands on the focus app", function()
        local world, spoon, wins = scenario()
        spoon:apply_layout(LAPTOP)
        world:advance(20)
        eq(fullscreenOrder(world, wins), "Chrome Zed Ghostty")
        eq(world.ignoredFullscreen, nil, "every fullscreen request hit a frontmost window")
        truthy(when(world, "Layout 'Laptop' complete"), "layout completed")
    end)

    it("hops Spaces through Mission Control without the blocking hs.spaces.gotoSpace", function()
        local world, spoon, wins = scenario()
        spoon:apply_layout(LAPTOP)
        world:advance(20)
        truthy(world.mc.opens > 0, "switched Spaces")
        eq(world.gotoCalls, nil)
        eq(world.mc.earlyClicks, 0)
        eq(world.mc.toggledMidAnimation, 0)
        eq(fullscreenOrder(world, wins), "Chrome Zed Ghostty")
        truthy(when(world, "Layout 'Laptop' complete"), "layout completed")
    end)

    it("uses hs.spaces.gotoSpace when fast_space_switch = false", function()
        local world, spoon, wins = scenario({ fast_space_switch = false })
        spoon:apply_layout(LAPTOP)
        world:advance(20)
        truthy((world.gotoCalls or 0) > 0, "switched with gotoSpace")
        eq(world.mc.opens, 0)
        eq(fullscreenOrder(world, wins), "Chrome Zed Ghostty")
    end)

    it("restarts an interrupted layout only after its Space switch has finished", function()
        local world, spoon = scenario()
        spoon:apply_layout(LAPTOP)
        for _ = 1, 4000 do -- run until a Space switch has opened Mission Control
            if world.mc.windows then break end
            world:advance(0.005)
        end
        truthy(world.mc.windows, "a switch is in flight")
        local opens = world.mc.opens
        spoon:apply_layout(TILING_ONLY)
        local closed
        for _ = 1, 400 do -- the in-flight switch still finishes, closing Mission Control
            world:advance(0.005)
            if not world.mc.windows then closed = world.clock break end
        end
        truthy(closed, "Mission Control closed")
        eq(world.mc.opens, opens, "Mission Control was not opened again meanwhile")
        world:advance(10)
        local restarted = when(world, "Applying layout 'Tiles'")
        truthy(restarted and restarted >= closed - 0.005,
            string.format("restarted at %s, Mission Control closed at %.3f", tostring(restarted), closed))
        eq(world.mc.toggledMidAnimation, 0)
        truthy(when(world, "Layout 'Tiles' complete"), "the new layout completed")
    end)

    -- After each hop back to Space 1, macOS puts its own most-recently-used window
    -- (Slack) in front a beat later, possibly over the window we just focused.
    for _, delay in ipairs({ 0.25, 0.35 }) do
        it(string.format("recovers when macOS re-focuses its own window %.2fs after a Space switch", delay), function()
            local world, spoon, wins = scenario({ refocus = delay })
            spoon:apply_layout(LAPTOP)
            world:advance(30)
            truthy((world.macosRefocuses or 0) > 0, "the scenario actually stole focus")
            eq(fullscreenOrder(world, wins), "Chrome Zed Ghostty")
            eq(world.ignoredFullscreen, nil, "no fullscreen request went to a background window")
        end)
    end

    it("restarts an interrupted layout immediately when nothing is animating", function()
        local world, spoon = scenario()
        spoon:apply_layout(TILING_ONLY)
        local t0 = world.clock
        spoon:apply_layout(LAPTOP) -- interrupts while the first layout is still running
        world:advance(0.05)
        local restarted = when(world, "Applying layout 'Laptop'")
        truthy(restarted and restarted - t0 < 0.05, "restarted right away, not after 0.3s: " .. tostring(restarted and restarted - t0))
    end)

    it("keeps the settle delay when interrupting right after a fullscreen request", function()
        local world, spoon = scenario()
        spoon:apply_layout(LAPTOP)
        -- run until Chrome's fullscreen was requested (its animation is in flight)
        for _ = 1, 400 do
            if (world.fullscreenRequests or 0) >= 1 then break end
            world:advance(0.01)
        end
        eq(world.fullscreenRequests, 1)
        local t0 = world.clock
        spoon:apply_layout(TILING_ONLY)
        world:advance(1)
        local restarted
        for _, entry in ipairs(world.log) do
            if entry.t >= t0 and entry.line:find("Applying layout 'Tiles'", 1, true) then restarted = entry.t break end
        end
        truthy(restarted and restarted - t0 >= 0.3 - 1e-9, "waited the settle delay: " .. tostring(restarted and restarted - t0))
    end)

    it("an interrupted layout never fullscreens a window afterwards", function()
        local world, spoon, wins = scenario()
        spoon:apply_layout(LAPTOP)
        -- Fullscreen Spaces are created last-first, so Ghostty goes first. Interrupt
        -- in the gap between focusing it and asking for fullscreen.
        for _ = 1, 2000 do
            if wins.Ghostty.focusCount > 0 and (world.fullscreenRequests or 0) == 0 then break end
            world:advance(0.005)
        end
        eq(world.fullscreenRequests or 0, 0, "interrupting before the fullscreen request")
        truthy(wins.Ghostty.focusCount > 0, "the focus step started")
        local requested = world.fullscreenRequests or 0
        spoon:apply_layout(TILING_ONLY)
        world:advance(10)
        eq(world.fullscreenRequests or 0, requested, "no fullscreen request after the interrupt")
    end)
end)
