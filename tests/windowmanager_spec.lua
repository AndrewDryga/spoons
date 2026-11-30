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
