-- shared/windows.lua: live window enumeration shared by WindowCycle and WindowQuickJump.

local mock = require("mock_hs")

local SCREEN = { x = 0, y = 0, w = 3840, h = 1620 }

local function load()
    return dofile(ROOT .. "/shared/windows.lua")
end

-- The user's real layout from the bug report: Slack, Ghostty (two native tabs),
-- Zed in the middle column, Chrome and Music on the right.
local function layout()
    local world = mock.new()
    local screen = world:addScreen{ name = "LG ULTRAGEAR+", frame = SCREEN }
    local slack = world:addApp{ name = "Slack" }
    local ghostty = world:addApp{ name = "Ghostty" }
    local zed = world:addApp{ name = "Zed" }
    local chrome = world:addApp{ name = "Google Chrome" }
    local music = world:addApp{ name = "Music" }
    local w = {}
    w.slack = world:addWindow{ app = slack, title = "SWIFT", frame = { x = 0, y = 25, w = 1059, h = 938 } }
    w.ghosttyHidden = world:addWindow{ app = ghostty, title = "caffeinate -dis", inactiveTab = true,
        frame = { x = 0, y = 971, w = 1059, h = 579 } }
    w.ghostty = world:addWindow{ app = ghostty, title = "…/Projects/os/blackwall", frame = { x = 0, y = 971, w = 1059, h = 579 } }
    w.zed = world:addWindow{ app = zed, title = "coop", frame = { x = 1063, y = 25, w = 1714, h = 1520 } }
    w.chrome = world:addWindow{ app = chrome, title = "Account settings", frame = { x = 2781, y = 25, w = 1059, h = 938 } }
    w.music = world:addWindow{ app = music, title = "Music", frame = { x = 2781, y = 971, w = 1059, h = 580 } }
    world.focused = w.zed
    return world, screen, w
end

local function labels(Windows, recs)
    local out = {}
    for i, rec in ipairs(recs) do out[i] = Windows.label(rec) end
    return table.concat(out, " | ")
end

describe("windows.currentSpaceWindows", function()
    it("returns on-screen windows sorted by column, then top to bottom", function()
        local world, screen = layout()
        local Windows = load()
        eq(labels(Windows, Windows.currentSpaceWindows(screen)),
            "Slack: SWIFT | Ghostty: …/Projects/os/blackwall | Zed: coop | Google Chrome: Account settings | Music: Music")
        local _ = world
    end)

    it("includes the visible native tab even when the window filter is stale (Ghostty bug)", function()
        local world, screen, w = layout()
        -- The cached filter holds the hidden tab and misses the visible one.
        world.filterWindows = { w.slack, w.ghosttyHidden, w.zed, w.chrome, w.music }
        local recs = load().currentSpaceWindows(screen)
        local ids = {}
        for _, rec in ipairs(recs) do ids[rec.id] = true end
        truthy(ids[w.ghostty:id()], "visible Ghostty tab missing")
        falsy(ids[w.ghosttyHidden:id()], "hidden Ghostty tab included")
    end)

    it("skips non-standard, tiny, minimized and hidden-app windows", function()
        local world, screen = layout()
        local app = world:addApp{ name = "Utility" }
        world:addWindow{ app = app, title = "HUD", subrole = "AXFloatingWindow", frame = { x = 500, y = 500, w = 300, h = 200 } }
        world:addWindow{ app = app, title = "tiny", frame = { x = 600, y = 600, w = 4, h = 4 } }
        world:addWindow{ app = app, title = "min", minimized = true, frame = { x = 700, y = 700, w = 300, h = 200 } }
        local hidden = world:addApp{ name = "Hidden", hidden = true }
        world:addWindow{ app = hidden, title = "h", frame = { x = 800, y = 800, w = 300, h = 200 } }
        eq(#load().currentSpaceWindows(screen), 5)
    end)

    it("only returns windows on the requested screen", function()
        local world, screen = layout()
        local laptop = world:addScreen{ name = "Built-in Retina Display", frame = { x = 3840, y = 0, w = 1512, h = 982 } }
        local notes = world:addApp{ name = "Notes" }
        world:addWindow{ app = notes, title = "todo", frame = { x = 3900, y = 30, w = 800, h = 600 } }
        local Windows = load()
        eq(#Windows.currentSpaceWindows(screen), 5)
        eq(labels(Windows, Windows.currentSpaceWindows(laptop)), "Notes: todo")
    end)

    it("only returns windows on the active Space", function()
        local world = mock.new()
        local screen = world:addScreen{ name = "Main", frame = SCREEN, spaces = { 1, 2 } }
        local app = world:addApp{ name = "Term" }
        world:addWindow{ app = app, title = "here", space = 1, frame = { x = 0, y = 0, w = 500, h = 500 } }
        world:addWindow{ app = app, title = "there", space = 2, frame = { x = 0, y = 0, w = 500, h = 500 } }
        local Windows = load()
        eq(labels(Windows, Windows.currentSpaceWindows(screen)), "Term: here")
        hs.spaces.gotoSpace(2)
        eq(labels(Windows, Windows.currentSpaceWindows(screen)), "Term: there")
    end)

    it("does not query apps that only own Dock/menu-bar-level windows", function()
        local world, screen = layout()
        local queried = {}
        local original = hs.application.applicationForPID
        hs.application.applicationForPID = function(pid) queried[pid] = true; return original(pid) end
        world.extraWindowList = { { kCGWindowOwnerPID = 9999, kCGWindowNumber = 5000, kCGWindowLayer = 25 } }
        load().currentSpaceWindows(screen)
        falsy(queried[9999], "status-item owner was queried over AX")
    end)

    it("survives dead PIDs and windows that die mid-read", function()
        local world, screen, w = layout()
        world.extraWindowList = { { kCGWindowOwnerPID = 4242, kCGWindowNumber = 6000, kCGWindowLayer = 0 } }
        w.music.dead = true
        w.music.inactiveTab = false
        -- dead windows are still listed by the window server for a moment
        local list = hs.window.list
        hs.window.list = function(all)
            local out = list(all)
            out[#out + 1] = { kCGWindowOwnerPID = w.music.app:pid(), kCGWindowNumber = w.music:id(), kCGWindowLayer = 0 }
            return out
        end
        local recs = load().currentSpaceWindows(screen)
        eq(#recs, 4)
    end)

    it("falls back to the window filter when hs.window.list is missing", function()
        local world, screen, w = layout()
        hs.window.list = nil
        local app = world:addApp{ name = "Utility" }
        local minimized = world:addWindow{ app = app, title = "min", minimized = true, frame = { x = 700, y = 700, w = 300, h = 200 } }
        world.filterWindows = { w.slack, w.zed, minimized }
        local Windows = load()
        eq(labels(Windows, Windows.currentSpaceWindows(screen)), "Slack: SWIFT | Zed: coop")
    end)

    it("returns an empty list for a nil screen", function()
        layout()
        eq(#load().currentSpaceWindows(nil), 0)
    end)
end)

describe("windows AX budget", function()
    it("reads each window at most 3 times and sorts with no AX calls", function()
        local world, screen = layout()
        -- 20 extra windows in a grid so the sort does real work
        local app = world:addApp{ name = "Grid" }
        for i = 1, 20 do
            world:addWindow{ app = app, title = "g" .. i,
                frame = { x = (i % 5) * 700, y = 30 + (i // 5) * 300, w = 600, h = 250 } }
        end
        local Windows = load()
        world.ax = 0
        local recs = Windows.currentSpaceWindows(screen)
        local count = #recs
        truthy(count >= 20, "expected the grid windows")
        -- isStandard + frame per window; titles are only read for exact position ties.
        truthy(world.ax <= count * 2 + 2, string.format("%d AX calls for %d windows", world.ax, count))
    end)

    it("reads titles lazily and only once per window", function()
        local world, screen = layout()
        local Windows = load()
        local recs = Windows.currentSpaceWindows(screen)
        world.ax = 0
        for _, rec in ipairs(recs) do Windows.label(rec) end
        for _, rec in ipairs(recs) do Windows.label(rec) end
        eq(world.ax, #recs)
    end)

    it("breaks exact position ties by label, then id", function()
        local world = mock.new()
        local screen = world:addScreen{ name = "Main", frame = SCREEN }
        local app = world:addApp{ name = "Stack" }
        world:addWindow{ app = app, id = 30, title = "b", frame = { x = 0, y = 0, w = 500, h = 500 } }
        world:addWindow{ app = app, id = 20, title = "a", frame = { x = 0, y = 0, w = 500, h = 500 } }
        world:addWindow{ app = app, id = 10, title = "a", frame = { x = 0, y = 0, w = 500, h = 500 } }
        local recs = load().currentSpaceWindows(screen)
        eq(recs[1].id, 10); eq(recs[2].id, 20); eq(recs[3].id, 30)
    end)
end)

describe("windows helpers", function()
    it("labels windows as 'App: Title' with fallbacks", function()
        local Windows = (function() mock.new(); return load() end)()
        local function rec(appName, title)
            return { appName = appName, window = { title = function() return title end } }
        end
        eq(Windows.label(rec("Zed", "main.lua")), "Zed: main.lua")
        eq(Windows.label(rec("Zed", "")), "Zed")
        eq(Windows.label(rec("", "untitled")), "untitled")
        eq(Windows.label(rec("", "")), "Window")
    end)

    it("isUsable rejects gone, minimized and hidden windows", function()
        local world, _, w = layout()
        local Windows = load()
        truthy(Windows.isUsable(w.zed))
        falsy(Windows.isUsable(nil))
        w.slack.minimized = true
        falsy(Windows.isUsable(w.slack))
        w.chrome.app.hidden = true
        falsy(Windows.isUsable(w.chrome))
        w.music.dead = true
        falsy(Windows.isUsable(w.music))
        local _ = world
    end)

    it("focusedScreen follows the frontmost window", function()
        local world, screen, w = layout()
        local laptop = world:addScreen{ name = "Built-in", frame = { x = 3840, y = 0, w = 1512, h = 982 } }
        local notes = world:addApp{ name = "Notes" }
        local note = world:addWindow{ app = notes, title = "n", frame = { x = 3900, y = 30, w = 800, h = 600 } }
        local Windows = load()
        world.focused = w.zed
        eq(Windows.focusedScreen(), screen)
        world.focused = note
        eq(Windows.focusedScreen(), laptop)
        world.focused = nil
        eq(Windows.focusedScreen(), screen)
    end)
end)

describe("vendored copies", function()
    local function read(path)
        local f = assert(io.open(path, "rb"))
        local s = f:read("a")
        f:close()
        return s
    end

    for _, spoon in ipairs({ "WindowCycle", "WindowQuickJump" }) do
        it(spoon .. ".spoon/windows.lua matches shared/windows.lua (run scripts/sync-shared.sh)", function()
            truthy(read(ROOT .. "/Spoons/" .. spoon .. ".spoon/windows.lua") == read(ROOT .. "/shared/windows.lua"),
                spoon .. ".spoon/windows.lua is out of date")
        end)
    end
end)

describe("windows.windowsByScreen", function()
    it("groups windows per screen in one window-server pass", function()
        local world, screen = layout()
        local laptop = world:addScreen{ name = "Built-in", frame = { x = 3840, y = 0, w = 1512, h = 982 } }
        local notes = world:addApp{ name = "Notes" }
        world:addWindow{ app = notes, title = "todo", frame = { x = 3900, y = 30, w = 800, h = 600 } }
        local Windows = load()
        local calls = 0
        local list = hs.window.list
        hs.window.list = function(all) calls = calls + 1; return list(all) end
        local groups = Windows.windowsByScreen({ laptop, screen })
        eq(calls, 1)
        eq(groups[1].screen, laptop)
        eq(labels(Windows, groups[1].windows), "Notes: todo")
        eq(#groups[2].windows, 5)
    end)
end)

describe("windows.screensFocusedFirst", function()
    it("puts the focused screen first, then the rest left to right", function()
        local world = mock.new()
        local left = world:addScreen{ name = "Left", frame = { x = -1920, y = 0, w = 1920, h = 1080 } }
        local main = world:addScreen{ name = "Main", frame = SCREEN }
        local right = world:addScreen{ name = "Right", frame = { x = 3840, y = 0, w = 1512, h = 982 } }
        local app = world:addApp{ name = "A" }
        world.focused = world:addWindow{ app = app, title = "t", frame = { x = 3900, y = 30, w = 500, h = 500 } }
        local order = load().screensFocusedFirst()
        eq(order[1], right); eq(order[2], left); eq(order[3], main)
    end)
end)
