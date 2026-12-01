---@diagnostic disable-next-line: undefined-global
local hs = hs

-- Configuration shared by modules
local config = {
    debug = false, -- enable/disable verbose logging
}

-- Command-line access (`hs -c '<lua>'`) for live debugging, reloads and tests.
-- Lets any process running as this user execute Lua inside Hammerspoon.
require("hs.ipc")

-- It is useful to have a visible sign that Hammerspoon has (re)loaded its config
hs.console.clearConsole()
print("")
print("================ Started ================")
print("")

-- Load WindowCycle Spoon (F18/F19 for cycling)
hs.loadSpoon("WindowCycle")
---@diagnostic disable-next-line: undefined-global
spoon.WindowCycle.debounceMs = 70
---@diagnostic disable-next-line: undefined-global
-- Hop is event-driven (polls for Space arrival + verifies the window is on the
-- target Space), so no fixed delay is needed. This is a minimum settle floor;
-- bump it (e.g. 0.05) only if you ever see the wrong window focused after a hop.
spoon.WindowCycle.spaceHopDelay = 0
if config.debug then
    ---@diagnostic disable-next-line: undefined-global
    spoon.WindowCycle.logger.level = "debug"
end
---@diagnostic disable-next-line: undefined-global
spoon.WindowCycle:bindHotkeys({
    prev = { { "" }, "f18" },
    next = { { "" }, "f19" }
}):start()

-- Load WindowQuickJump Spoon (F20 for badge jumping)
hs.loadSpoon("WindowQuickJump")
---@diagnostic disable-next-line: undefined-global
spoon.WindowQuickJump.maxWindows = 35
if config.debug then
    ---@diagnostic disable-next-line: undefined-global
    spoon.WindowQuickJump.logger.level = "debug"
end
---@diagnostic disable-next-line: undefined-global
spoon.WindowQuickJump:bindHotkeys({
    toggle = { { "" }, "f20" }
}):start()

-- Load ShowKeyPresses Spoon (keystroke overlay for demos and recordings). Off by
-- default; ⌥⌘K turns it on and off (Left ⌥ + Left ⌘ + ⌥/Enter + K on the keyboard:
-- macOS doesn't distinguish the two ⌥ keys). Load after WindowQuickJump so taps
-- observe digits in number mode.
hs.loadSpoon("ShowKeyPresses")
---@diagnostic disable-next-line: undefined-global
spoon.ShowKeyPresses:configure({
    showText = true, -- shows typed characters too
    position = "center",
    fontSize = 26,
    maxPills = 2,
    pillBg   = { white = 0, alpha = 0.72 },
}):bindHotkeys({
    toggle = { { "alt", "cmd" }, "k" }
})

-- Load Meetings Spoon: meeting reminders from macOS Calendar. Menu bar countdown,
-- heads-up and start cards with one-click Join, ⌥⌘M joins the current or next
-- meeting, ⌥⌘A opens today's agenda. The first start builds a small helper app and
-- macOS asks once to allow calendar access.
hs.loadSpoon("Meetings")
---@diagnostic disable-next-line: undefined-global
spoon.Meetings:bindHotkeys({
    join = { { "alt", "cmd" }, "m" },
    agenda = { { "alt", "cmd" }, "a" },
}):start()

-- Load DeskLights Spoon: the Razer mouse mat glows in the underglow color of the Dygma
-- Defy's active layer, and doubles as a notification light:
--   spoon.DeskLights:notify({ color = "#FF3B30", effect = "pulse", count = 3 })
-- The keyboard is only read, never changed; Bazecor works as usual. The first start
-- builds a small helper.
hs.loadSpoon("DeskLights")
---@diagnostic disable-next-line: undefined-global
spoon.DeskLights:start()

-- Declarative per-screen tiles/layouts and multiscreen orchestration
local function printDisplays()
    local list = hs.screen.allScreens()
    print(string.format("[init] screens: %d", #list))
    for i, s in ipairs(list) do
        print(string.format("[init]   %d) %s", i, s:name() or ""))
    end
end

if config.debug then
    printDisplays()
end

-- Bundle IDs used across layouts
-- You can get Bundle ID using `osascript -e 'id of app "Dash"'`
local bundle_ids = {
    zed         = "dev.zed.Zed",
    ghostty     = "com.mitchellh.ghostty",
    chrome      = "com.google.Chrome",
    slack       = "com.tinyspeck.slackmacgap",
    dash        = "com.kapeli.dashdoc",
    -- chatgpt     = "com.openai.codex",
    apple_music = "com.apple.Music",
}

-- Golden ratio, for proportional grids.
local PHI = (1 + math.sqrt(5)) / 2

-- Per-screen declarative configuration:
local screens_config = {
    ["LG ULTRAGEAR+"] = {
        -- Golden-ratio grid on the screen's usable area: side | center | side columns
        -- at 1 : φ : 1 with 4px gaps; the side columns split φ : 1 into top/bottom
        -- rows with a 2px gap. On the LG's 3840x1520 usable area that is exactly
        -- 1059 | 1714 | 1059 wide and 938 / 580 tall; sizes follow the usable area,
        -- so a moved Dock or another monitor needs no edits.
        grid = { columns = { 1, PHI, 1 }, rows = { PHI, 1 }, gap = { x = 4, y = 2 } },
        tiles = {
            ["Top"]          = { col = 2 }, -- center column, full height
            ["Top Left"]     = { col = 1, row = 1 },
            ["Bottom Left"]  = { col = 1, row = 2 },
            ["Top Right"]    = { col = 3, row = 1 },
            ["Bottom Right"] = { col = 3, row = 2 },
        },
        layouts = {
            {
                name = "Editor",
                hotkey = { mods = { "cmd" }, key = "1" },
                focusApp = bundle_ids.zed,
                space_layouts = {
                    [1] = {
                        ["Top"]          = { bundle_ids.zed },
                        ["Top Left"]     = { bundle_ids.slack },
                        ["Bottom Left"]  = { bundle_ids.ghostty },
                        ["Top Right"]    = { bundle_ids.chrome },
                        ["Bottom Right"] = { bundle_ids.dash, bundle_ids.apple_music },
                    },
                },
            },
            {
                name = "Browser",
                hotkey = { mods = { "cmd" }, key = "2" },
                focusApp = bundle_ids.chrome,
                space_layouts = {
                    [1] = {
                        ["Top"]          = { bundle_ids.chrome },
                        ["Top Left"]     = { bundle_ids.slack },
                        ["Top Right"]    = { bundle_ids.zed },
                        ["Bottom Left"]  = { bundle_ids.ghostty },
                        ["Bottom Right"] = { bundle_ids.apple_music, bundle_ids.dash },
                    },
                },
            },
            -- Used for testing
            -- {
            --     name = "Browser",
            --     hotkey = { mods = { "cmd" }, key = "2" },
            --     focusApp = bundle_ids.chrome,
            --     space_layouts = {
            --         [1] = {
            --             ["Center"]       = { bundle_ids.apple_music },
            --             ["Top Left"]     = { bundle_ids.slack },
            --             ["Top Right"]    = { bundle_ids.dash },
            --             ["Bottom Right"] = { },
            --         },

            --         [2] = { bundle_ids.chrome },
            --         [3] = { bundle_ids.zed },
            --         [4] = { bundle_ids.ghostty },
            --     },
            -- },
            {
                name = "Terminal",
                hotkey = { mods = { "cmd" }, key = "3" },
                focusApp = bundle_ids.ghostty,
                space_layouts = {
                    [1] = {
                        ["Top"]          = { bundle_ids.ghostty },
                        ["Top Left"]     = { bundle_ids.slack },
                        ["Top Right"]    = { bundle_ids.chrome },
                        ["Bottom Left"]  = { bundle_ids.zed },
                        ["Bottom Right"] = { bundle_ids.apple_music, bundle_ids.dash },
                    },
                },
            },
        },
    },

    ["Built-in Retina Display"] = {
        tiles = {
            ["Center"]       = { anchor = "center", w = 1000, h = 800 },
            ["Top Left"]     = { anchor = "top-left", wPct = 0.5, hPct = 1.00 },
            ["Top Right"]    = { anchor = "top-right", wPct = 0.5, hPct = 0.5 },
            ["Bottom Right"] = { anchor = "bottom-right", wPct = 0.5, hPct = 0.5 },
        },
        layouts = {
            {
                name = "Chrome",
                hotkey = { mods = { "cmd" }, key = "1" },
                focusApp = bundle_ids.chrome,
                space_layouts = {
                    [1] = {
                        ["Center"]       = { bundle_ids.apple_music },
                        ["Top Left"]     = { bundle_ids.slack },
                        ["Top Right"]    = { bundle_ids.dash },
                        ["Bottom Right"] = { },
                    },

                    [2] = { bundle_ids.chrome },
                    [3] = { bundle_ids.zed },
                    [4] = { bundle_ids.ghostty },
                },
            },
            {
                name = "Editor",
                hotkey = { mods = { "cmd" }, key = "2" },
                focusApp = bundle_ids.zed,
                space_layouts = {
                    [1] = {
                        ["Center"]       = { bundle_ids.apple_music },
                        ["Top Left"]     = { bundle_ids.slack },
                        ["Top Right"]    = { bundle_ids.dash },
                        ["Bottom Right"] = { },
                    },

                    [2] = { bundle_ids.chrome },
                    [3] = { bundle_ids.zed },
                    [4] = { bundle_ids.ghostty },
                },
            },
            {
                name = "Terminal",
                hotkey = { mods = { "cmd" }, key = "3" },
                focusApp = bundle_ids.ghostty,
                space_layouts = {
                    [1] = {
                        ["Center"]       = { bundle_ids.apple_music },
                        ["Top Left"]     = { bundle_ids.slack },
                        ["Top Right"]    = { bundle_ids.dash },
                        ["Bottom Right"] = { },
                    },

                    [2] = { bundle_ids.chrome },
                    [3] = { bundle_ids.zed },
                    [4] = { bundle_ids.ghostty },
                },
            },
        },
    },
}

-- Load WindowManager Spoon for tiling/layout management
hs.loadSpoon("WindowManager")
---@diagnostic disable-next-line: undefined-global
spoon.WindowManager:configure({
    -- Default screen will be used if not other screen matches
    defaultScreenName = "Built-in Retina Display",
    debug = config.debug,
    notifications = false, -- Enable/disable visual notifications (set to false to disable)
    startup_delay = 0.2,   -- Delay before auto-applying layout on startup (seconds)
    profiles = screens_config,
}):bindHotkeys({
    -- Capture the current arrangement as a ready-to-paste layout (clipboard + console):
    -- ⌥⌘; (Left ⌥ + Left ⌘ + ⌥/Enter + ;). ⌥⌘L would take over Downloads in Chrome/Finder.
    capture = { { "alt", "cmd" }, ";" },
}):start()
