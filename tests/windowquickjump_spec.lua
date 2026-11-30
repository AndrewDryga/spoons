-- WindowQuickJump: label overlay + key capture.

local mock = require("mock_hs")

local SCREEN = { x = 0, y = 0, w = 3840, h = 1620 }
local LAPTOP = { x = 3840, y = 0, w = 1512, h = 982 }

local function setup(opts)
    opts = opts or {}
    local world = mock.new()
    local screen = world:addScreen{ name = "Main", frame = SCREEN }
    local wins = {}
    local n = opts.windows or 4
    for i = 1, n do
        local app = world:addApp{ name = "App" .. i }
        wins[i] = world:addWindow{ app = app, title = opts.title or ("win " .. i),
            frame = { x = (i - 1) * 150, y = 30, w = 140, h = 400 } }
    end
    world.focused = wins[1]
    local spoon = loadSpoon("WindowQuickJump")
    for k, v in pairs(opts.config or {}) do spoon[k] = v end
    spoon:bindHotkeys({ toggle = { { "" }, "f20" } }):start()
    return world, spoon, wins, screen
end

-- Badges drawn into the per-display overlay canvases, in label order. Each is
-- { pill, key, label, title, ring, canvas, <part>Index }, from element ids "badge<n>.<part>".
local function badgeList(world)
    local list = {}
    for _, c in ipairs(world:liveCanvases()) do
        for index, e in ipairs(c.elements) do
            local n, part = (e.id or ""):match("^badge(%d+)%.(%a+)$")
            if n then
                n = tonumber(n)
                list[n] = list[n] or { canvas = c }
                list[n][part] = e
                list[n][part .. "Index"] = index
            end
        end
    end
    return list
end

local function countBadges(world) return #badgeList(world) end

-- "LABEL=title" for each badge, in label order.
local function badges(world)
    local out = {}
    for _, b in ipairs(badgeList(world)) do out[#out + 1] = b.label.text .. "=" .. b.title.text end
    return table.concat(out, " | ")
end

local function chips(world)
    local out = {}
    for _, b in ipairs(badgeList(world)) do out[#out + 1] = b.label.text end
    return table.concat(out, " ")
end

-- A badge's frame in screen coordinates.
local function badgeRect(b)
    local pill = b.pill.frame
    return { x = b.canvas._frame.x + pill.x, y = b.canvas._frame.y + pill.y, w = pill.w, h = pill.h }
end

local function dimmed(world)
    local out = {}
    for _, b in ipairs(badgeList(world)) do
        if b.label.textColor.alpha < 0.5 then out[#out + 1] = b.label.text end
    end
    return table.concat(out, " ")
end

describe("WindowQuickJump labels", function()
    it("labels windows with home-row keys in column order", function()
        local world = setup()
        world:press("f20")
        eq(badges(world), "A=App1: win 1 | S=App2: win 2 | D=App3: win 3 | F=App4: win 4")
    end)

    it("switches to prefix-free two-letter labels past the number of keys, keeping the first keys single", function()
        local world = setup({ windows = 12 })
        world:press("f20")
        eq(chips(world), "A S D F G H J K LA LS LD LF")
    end)

    it("honors custom hintChars (e.g. the old digits)", function()
        local world = setup({ windows = 3, config = { hintChars = "123456789" } })
        world:press("f20")
        eq(chips(world), "1 2 3")
    end)

    it("falls back to the default keys if hintChars has fewer than 2 characters", function()
        local world = setup({ windows = 2, config = { hintChars = "x" } })
        world:press("f20")
        eq(chips(world), "A S")
    end)

    it("caps the number of labels at maxWindows", function()
        local world = setup({ windows = 6, config = { maxWindows = 3 } })
        world:press("f20")
        eq(countBadges(world), 3)
    end)

    it("highlights the focused window's badge", function()
        local world = setup()
        world:press("f20")
        local list = badgeList(world)
        eq(list[1].pill.fillColor.blue, 1.0, "focused pill is blue")
        truthy(list[2].pill.fillColor.blue < 0.2, "other pills are dark")
    end)

    local function outline(b) return b.ring end

    it("outlines the whole badge, keycap included, drawn on top", function()
        local world = setup()
        world:press("f20")
        local b = badgeList(world)[2]
        local pill, o = b.pill.frame, outline(b)
        eq(o.action, "stroke")
        eq(o.strokeWidth, 1)
        eq(o.frame.x, pill.x + 0.5, "hugs the pill's left edge (inset by half the stroke)")
        eq(o.frame.w, pill.w - 1, "spans the full badge width")
        eq(o.roundedRectRadii.xRadius, b.pill.roundedRectRadii.xRadius - 0.5, "concentric with the pill")
        eq(b.ringIndex, b.pillIndex + 4, "outline is the badge's last element, so nothing covers it")
    end)

    it("uses the lime accent outline in dark mode and in light mode", function()
        for _, style in ipairs({ "Dark", "Light" }) do
            local world = mock.new()
            world.interfaceStyle = (style == "Dark") and "Dark" or false
            world:addScreen{ name = "Main", frame = SCREEN }
            local a = world:addApp{ name = "A" }
            local b = world:addApp{ name = "B" }
            world.focused = world:addWindow{ app = a, title = "a", frame = { x = 0, y = 30, w = 300, h = 300 } }
            world:addWindow{ app = b, title = "b", frame = { x = 400, y = 30, w = 300, h = 300 } }
            loadSpoon("WindowQuickJump"):bindHotkeys({ toggle = { {}, "f20" } }):start()
            world:press("f20")
            local c = badgeList(world)
            eq(outline(c[2]).strokeColor.green, 0.941, style .. ": lime outline")
            eq(c[2].key.fillGradientColors[2].green, 0.941, style .. ": lime keycap")
            eq(outline(c[1]).strokeColor.blue, 0.75, style .. ": focused badge outline is deep blue")
        end
    end)

    it("draws no outline when badgeBorderWidth is 0", function()
        local world = setup({ config = { badgeBorderWidth = 0 } })
        world:press("f20")
        eq(badgeList(world)[1].ring, nil)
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
        local c = badgeList(world)
        eq(#c, 3)
        for i = 2, 3 do
            local a, b = badgeRect(c[i - 1]), badgeRect(c[i])
            truthy(b.y >= a.y + a.h, "badge " .. i .. " overlaps")
        end
    end)

    it("truncates long non-ASCII titles on character boundaries", function()
        local title = string.rep("Увійти або створити обліковий запис ", 6)
        local world = setup({ windows = 1, title = title })
        world:press("f20")
        local shown = badgeList(world)[1].title.text
        truthy(utf8.len(shown), "truncated title is not valid UTF-8: " .. shown)
        truthy(#shown < #title, "title was not truncated")
        eq(shown:sub(-3), "…")
        eq(world.invalidUtf8, nil, "measured an invalid UTF-8 string")
    end)
end)

describe("WindowQuickJump badge geometry", function()
    local function first(opts)
        local world = setup(opts)
        world:press("f20")
        return badgeList(world)[1], world
    end

    it("draws a square keycap inset evenly, with corners concentric to the pill", function()
        local b = first()
        local p, k = b.pill.frame, b.key.frame
        eq(k.w, k.h, "single-letter keycap is square")
        eq(k.x - p.x, 3); eq(k.y - p.y, 3)
        eq(p.y + p.h - (k.y + k.h), 3, "bottom inset matches")
        eq(b.key.roundedRectRadii.xRadius, b.pill.roundedRectRadii.xRadius - 3, "concentric corners")
    end)

    it("gives every single-letter label the same square keycap, even wide glyphs", function()
        local world = setup({ windows = 5 })
        world:press("f20")
        for _, b in ipairs(badgeList(world)) do
            local k = b.key.frame
            eq(k.w, 24, b.label.text .. " keycap width"); eq(k.h, 24)
        end
    end)

    it("centers the label on the keycap horizontally", function()
        local b = first()
        eq(b.label.frame.x, b.key.frame.x)
        eq(b.label.frame.w, b.key.frame.w)
        eq(b.label.textAlignment, "center")
    end)

    it("puts label and title on one baseline, centered on the badge and snapped to pixels", function()
        local b, _ = first()
        eq(b.label.frame.y, b.title.frame.y, "same baseline")
        local size = 15
        local ascender, cap = size * 0.9668, size * 0.7046 -- mock has no hs.styledtext: fallback metrics
        local baseline = b.label.frame.y + ascender - b.pill.frame.y
        local capCenter = baseline - cap / 2
        truthy(math.abs(capCenter - b.pill.frame.h / 2) <= 0.5, "caps centered within one 2x pixel: " .. capCenter)
        local onGrid = (baseline * 2) % 1
        truthy(onGrid < 1e-6 or onGrid > 1 - 1e-6, "baseline on the 2x pixel grid: " .. baseline)
    end)

    it("snaps the baseline to whole points on a 1x display", function()
        local world = mock.new()
        world:addScreen{ name = "Main", frame = SCREEN, scale = 1 }
        local app = world:addApp{ name = "A" }
        world:addWindow{ app = app, title = "w", frame = { x = 0, y = 30, w = 300, h = 300 } }
        loadSpoon("WindowQuickJump"):bindHotkeys({ toggle = { {}, "f20" } }):start()
        world:press("f20")
        local b = badgeList(world)[1]
        local baseline = b.label.frame.y + 15 * 0.9668 - b.pill.frame.y
        truthy(math.abs(baseline - math.floor(baseline + 0.5)) < 1e-6, "baseline on whole points: " .. baseline)
    end)

    it("gives every label of the same length an identical keycap", function()
        local world = setup({ windows = 12 })
        -- make glyph widths differ so "LA" and "LS" would size differently on their own
        local measure = hs.drawing.getTextDrawingSize
        hs.drawing.getTextDrawingSize = function(text, style)
            local size = measure(text, style)
            if text:find("S") then size.w = size.w + 3 end
            return size
        end
        world:press("f20")
        local widths = {}
        for _, b in ipairs(badgeList(world)) do
            local text = b.label.text
            widths[#text] = widths[#text] or b.key.frame.w
            eq(b.key.frame.w, widths[#text], text .. " keycap width")
        end
    end)

    it("widens the keycap for two-letter labels, keeping the same height", function()
        local world = setup({ windows = 12 })
        world:press("f20")
        local c = badgeList(world)
        local single, double = c[1].key.frame, c[12].key.frame
        eq(double.h, single.h)
        truthy(double.w > single.w, "two-letter keycap is wider")
    end)

    it("draws all of a display's badges into one canvas, shown once", function()
        local b, world = first()
        truthy(b.pill.withShadow, "badges keep their shadow")
        local canvases = world:liveCanvases()
        eq(#canvases, 1, "one canvas for the display")
        eq(countBadges(world), 4)
        eq(canvases[1].showCount, 1, "shown once")
        eq(canvases[1]._frame.w, SCREEN.w); eq(canvases[1]._frame.h, SCREEN.h)
    end)

    it("uses one canvas per display", function()
        local world = mock.new()
        world:addScreen{ name = "Main", frame = SCREEN }
        world:addScreen{ name = "Laptop", frame = LAPTOP }
        local a, b = world:addApp{ name = "A" }, world:addApp{ name = "B" }
        world.focused = world:addWindow{ app = a, title = "a", frame = { x = 0, y = 30, w = 300, h = 300 } }
        world:addWindow{ app = b, title = "b", frame = { x = 3900, y = 30, w = 300, h = 300 } }
        world:addWindow{ app = b, title = "c", frame = { x = 800, y = 30, w = 300, h = 300 } }
        loadSpoon("WindowQuickJump"):bindHotkeys({ toggle = { {}, "f20" } }):start()
        world:press("f20")
        eq(countBadges(world), 3)
        eq(#world:liveCanvases(), 2, "two badges on Main share one canvas")
    end)

    it("keeps badges inside the screen for windows at its right edge", function()
        local world = mock.new()
        world:addScreen{ name = "Main", frame = SCREEN }
        local app = world:addApp{ name = "Edge" }
        world:addWindow{ app = app, title = "a long window title that makes a wide badge",
            frame = { x = SCREEN.w - 120, y = 30, w = 120, h = 300 } }
        loadSpoon("WindowQuickJump"):bindHotkeys({ toggle = { {}, "f20" } }):start()
        world:press("f20")
        local r = badgeRect(badgeList(world)[1])
        truthy(r.x + r.w <= SCREEN.x + SCREEN.w - 4, "badge ends inside the screen: " .. (r.x + r.w))
    end)
end)

describe("WindowQuickJump typing", function()
    it("jumps on a single-key label and consumes the key", function()
        local world, _, wins = setup()
        world:press("f20")
        eq(world:key{ key = "d" }, true)
        eq(wins[3].focusCount, 1)
        eq(countBadges(world), 0)
    end)

    it("is case-insensitive", function()
        local world, _, wins = setup()
        world:press("f20")
        world:key{ key = "s", chars = "S", flags = { shift = true } }
        eq(wins[2].focusCount, 1)
    end)

    it("narrows on the first key of a two-letter label and jumps on the second", function()
        local world, _, wins = setup({ windows = 12 })
        world:press("f20")
        eq(world:key{ key = "l" }, true)
        eq(countBadges(world), 12, "overlay stays up mid-label")
        eq(dimmed(world), "A S D F G H J K", "non-matching badges dim")
        world:key{ key = "s" }
        eq(wins[10].focusCount, 1)
        eq(countBadges(world), 0)
    end)

    it("backspace undoes the typed prefix", function()
        local world, _, wins = setup({ windows = 12 })
        world:press("f20")
        world:key{ key = "l" }
        eq(world:key{ key = "delete", code = 51, chars = "\8" }, true)
        eq(dimmed(world), "")
        world:key{ key = "a" }
        eq(wins[1].focusCount, 1)
    end)

    it("a non-label key closes and passes through when nothing was typed", function()
        local world, _, wins = setup()
        world:press("f20")
        eq(world:key{ key = "q" }, false)
        eq(countBadges(world), 0)
        for _, w in ipairs(wins) do eq(w.focusCount, 0) end
    end)

    it("a non-label key mid-label closes without leaking into the app", function()
        local world = setup({ windows = 12 })
        world:press("f20")
        world:key{ key = "l" }
        eq(world:key{ key = "q" }, true)
        eq(countBadges(world), 0)
    end)

    it("shortcuts close the overlay and pass through instead of jumping (⌘A)", function()
        local world, _, wins = setup()
        world:press("f20")
        eq(world:key{ key = "a", flags = { cmd = true } }, false)
        eq(wins[1].focusCount, 0)
        eq(countBadges(world), 0)
    end)

    it("closes on Escape and consumes it", function()
        local world = setup()
        world:press("f20")
        eq(world:key{ key = "escape", chars = "\27" }, true)
        eq(countBadges(world), 0)
    end)

    it("stays open for modifier-only events", function()
        local world = setup()
        world:press("f20")
        eq(world:key{ type = hs.eventtap.event.types.keyDown, code = 55, chars = "" }, false)
        eq(countBadges(world), 4)
    end)

    -- The mock delivers keys to event taps before hotkeys (as remappers like Hyperkey
    -- imply for real input). Couldn't be confirmed live: Hammerspoon's synthetic
    -- keystrokes don't trigger its own hotkeys. The fix is harmless if taps never see it.
    it("closes when the toggle key is pressed again (does not reopen)", function()
        local world = setup()
        world:press("f20")
        world:key{ key = "f20", chars = "\u{F717}" }
        eq(countBadges(world), 0, "overlay should be closed")
        eq(world:runningTimers(), 0, "no dismiss/retry/tab timers left behind")
    end)

    it("does not treat the bare letter of a ⌘⌥J toggle as the toggle", function()
        local world = mock.new()
        world:addScreen{ name = "Main", frame = SCREEN }
        local wins = {}
        for i = 1, 8 do
            local app = world:addApp{ name = "A" .. i }
            wins[i] = world:addWindow{ app = app, title = "w", frame = { x = i * 150, y = 30, w = 140, h = 300 } }
        end
        loadSpoon("WindowQuickJump"):bindHotkeys({ toggle = { { "⌘", "option" }, "j" } }):start()
        world:press("j")
        world:key{ key = "j" } -- plain J = the 7th label
        eq(wins[7].focusCount, 1)
    end)

    it("closes on ⌘⌥J while open", function()
        local world = mock.new()
        world:addScreen{ name = "Main", frame = SCREEN }
        local app = world:addApp{ name = "A" }
        world:addWindow{ app = app, title = "w", frame = { x = 0, y = 30, w = 300, h = 300 } }
        loadSpoon("WindowQuickJump"):bindHotkeys({ toggle = { { "cmd", "alt" }, "j" } }):start()
        world:press("j")
        eq(world:key{ key = "j", flags = { cmd = true, alt = true } }, true)
        eq(countBadges(world), 0)
    end)
end)

describe("WindowQuickJump displays", function()
    local function twoScreens(config)
        local world = mock.new()
        world:addScreen{ name = "Main", frame = SCREEN }
        world:addScreen{ name = "Built-in", frame = LAPTOP }
        local zed = world:addApp{ name = "Zed" }
        local notes = world:addApp{ name = "Notes" }
        local main = world:addWindow{ app = zed, title = "main", frame = { x = 0, y = 30, w = 800, h = 600 } }
        local laptop = world:addWindow{ app = notes, title = "todo", frame = { x = 3900, y = 30, w = 800, h = 600 } }
        local spoon = loadSpoon("WindowQuickJump")
        for k, v in pairs(config or {}) do spoon[k] = v end
        spoon:bindHotkeys({ toggle = { {}, "f20" } }):start()
        return world, main, laptop
    end

    it("labels windows on every display, the focused display first", function()
        local world, main, laptop = twoScreens()
        world.focused = main
        world:press("f20")
        eq(badges(world), "A=Zed: main | S=Notes: todo")
        world:key{ key = "s" }
        eq(laptop.focusCount, 1)
        world.focused = laptop
        world:press("f20")
        eq(badges(world), "A=Notes: todo | S=Zed: main")
    end)

    it("labels only the focused display when allScreens is false", function()
        local world, main = twoScreens({ allScreens = false })
        world.focused = main
        world:press("f20")
        eq(badges(world), "A=Zed: main")
    end)
end)

describe("WindowQuickJump lifecycle", function()
    it("auto-dismisses after 5 seconds", function()
        local world = setup()
        world:press("f20")
        world:advance(4.9)
        eq(countBadges(world), 4)
        world:advance(0.2)
        eq(countBadges(world), 0)
    end)

    it("retries once when no windows are found yet", function()
        local world = setup({ windows = 0 })
        world:press("f20")
        eq(countBadges(world), 0)
        local app = world:addApp{ name = "Late" }
        world:addWindow{ app = app, title = "arrived", frame = { x = 0, y = 30, w = 400, h = 300 } }
        world:advance(0.2)
        eq(badges(world), "A=Late: arrived")
    end)

    it("gives up quietly after the retry finds nothing", function()
        local world = setup({ windows = 0 })
        world:press("f20")
        world:advance(1)
        eq(countBadges(world), 0)
        for _, tap in ipairs(world.taps) do falsy(tap.running) end
    end)

    it("binds with no modifiers when given { '' }", function()
        local world = setup()
        eq(#world.hotkeys, 1)
        eq(#world.hotkeys[1].mods, 0)
        eq(world.hotkeys[1].key, "f20")
    end)

    it("makes at most ~3 AX calls per window for the window pass", function()
        local world = setup({ windows = 12 })
        world.ax = 0
        world:press("f20")
        eq(countBadges(world), 12)
        truthy(world.ax <= 12 * 3 + 4, world.ax .. " AX calls for 12 windows")
    end)

    it("toggle() shows and hides the overlay (documented API)", function()
        local world, spoon = setup()
        eq(spoon:toggle(), spoon)
        eq(countBadges(world), 4)
        spoon:toggle()
        eq(countBadges(world), 0)
    end)

    it("toggle() is a no-op before start()", function()
        local world = mock.new()
        world:addScreen{ name = "Main", frame = SCREEN }
        loadSpoon("WindowQuickJump"):toggle()
        eq(countBadges(world), 0)
    end)

    it("stop() removes the overlay, tap, timers and hotkey", function()
        local world, spoon = setup()
        world:press("f20")
        spoon:stop()
        eq(countBadges(world), 0)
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
