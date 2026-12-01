-- A small fake Hammerspoon (`hs`) for unit-testing the spoons outside Hammerspoon.
--
-- It models just enough of a window server to exercise real spoon code: screens,
-- apps and windows, Spaces (a window is on screen when its Space is the active one
-- on its screen), native tabs (inactive tabs are hidden from AX and off screen), a
-- manual clock with timers, hotkeys, event taps and canvases.
--
-- Every Accessibility-backed hs.window method bumps `world.ax`, so tests can assert
-- AX call budgets (each real AX call is a round trip into the owning app).
--
-- Usage:
--   local world = require("mock_hs").new()   -- installs a fresh global `hs`
--   local screen = world:addScreen{ name = "Main", frame = { x = 0, y = 0, w = 1000, h = 800 } }
--   local app = world:addApp{ name = "Zed", bundleID = "dev.zed.Zed" }
--   local win = world:addWindow{ app = app, title = "main.lua", frame = { x = 0, y = 25, w = 500, h = 400 } }
--   world:advance(0.5)                       -- run timers due in the next 0.5s

local M = {}

local function copyRect(r)
    return { x = r.x, y = r.y, w = r.w, h = r.h }
end

local function overlapArea(a, b)
    local w = math.min(a.x + a.w, b.x + b.w) - math.max(a.x, b.x)
    local h = math.min(a.y + a.h, b.y + b.h) - math.max(a.y, b.y)
    if w <= 0 or h <= 0 then return 0 end
    return w * h
end

local KEYCODES = {
    a = 0, s = 1, d = 2, f = 3, h = 4, g = 5, z = 6, x = 7, c = 8, v = 9, b = 11, q = 12,
    w = 13, e = 14, r = 15, y = 16, t = 17, ["1"] = 18, ["2"] = 19, ["3"] = 20, ["4"] = 21,
    ["6"] = 22, ["5"] = 23, equal = 24, ["9"] = 25, ["7"] = 26, minus = 27, ["8"] = 28,
    ["0"] = 29, rightbracket = 30, o = 31, u = 32, leftbracket = 33, i = 34, p = 35,
    ["return"] = 36, l = 37, j = 38, quote = 39, k = 40, semicolon = 41, backslash = 42,
    comma = 43, slash = 44, n = 45, m = 46, period = 47, tab = 48, space = 49, grave = 50,
    delete = 51, escape = 53, f17 = 64, f18 = 79, f19 = 80, f20 = 90, f5 = 96, f6 = 97,
    f7 = 98, f3 = 99, f8 = 100, f9 = 101, f11 = 103, f13 = 105, f16 = 106, f14 = 107,
    f10 = 109, f12 = 111, f15 = 113, home = 115, pageup = 116, forwarddelete = 117, f4 = 118,
    ["end"] = 119, f2 = 120, pagedown = 121, f1 = 122, left = 123, right = 124, down = 125,
    up = 126,
}

function M.new()
    local world = {
        ax = 0,              -- Accessibility calls made through hs.window methods
        textMeasures = 0,    -- hs.drawing.getTextDrawingSize calls
        clock = 1000.0,      -- seconds (hs.timer.secondsSinceEpoch)
        timers = {},
        hotkeys = {},
        taps = {},
        canvases = {},
        alerts = {},
        notifications = {},
        apps = {},           -- by pid
        appList = {},
        windows = {},        -- z-order, front first
        screens = {},
        activeSpace = {},    -- screen uuid -> active space id
        spacesByScreen = {}, -- screen uuid -> { space ids }
        focused = nil,
        installed = {},      -- bundle ID -> path (hs.application.pathForBundleID)
        extraWindowList = {},-- extra hs.window.list entries (status items, etc.)
        filterWindows = nil, -- hs.window.filter.defaultCurrentSpace contents (defaults to AX-visible windows)
        executeResult = "",
        nextPid = 100,
        nextWid = 1,
        -- Mission Control, timed as measured on macOS 15 (see shared/spaces.lua): its
        -- Spaces bar shows up in the Dock's AX tree `mcAxDelay` after opening, but a
        -- click only switches once the opening animation (`mcOpenAnimation`) is over;
        -- an earlier click closes it on the current Space. Closing takes
        -- `mcCloseAnimation`. `toggledMidAnimation` counts toggles while it was still
        -- animating (that can leave a display black on real macOS).
        mc = { ax = false, windows = false, opens = 0, toggles = 0, clicks = 0, earlyClicks = 0,
            toggledMidAnimation = 0, generation = 0 },
        mcAxDelay = 0.05,
        mcOpenAnimation = 0.265,
        mcCloseAnimation = 0.28,
    }

    -- A fresh Hammerspoon has no Space switch in flight (shared/spaces.lua keeps its
    -- cross-spoon lock in package.loaded, which outlives a mock world).
    package.loaded["spoons.shared.spaces.lock"] = nil

    ----------------------------------------------------------------------------
    -- Clock and timers
    ----------------------------------------------------------------------------

    local function newTimer(interval, fn, repeating)
        local t = { interval = interval, fn = fn, repeating = repeating, isRunning = false }
        function t:start()
            self.isRunning = true
            self.fireAt = world.clock + self.interval
            world.timers[#world.timers + 1] = self
            return self
        end
        function t:stop() self.isRunning = false; return self end
        function t:running() return self.isRunning end
        return t
    end

    --- Advance the clock by `dt` seconds, firing due timers in time order.
    function world:advance(dt)
        local target = self.clock + (dt or 0)
        while true do
            local nextTimer
            for _, t in ipairs(self.timers) do
                if t.isRunning and t.fireAt <= target and (not nextTimer or t.fireAt < nextTimer.fireAt) then
                    nextTimer = t
                end
            end
            if not nextTimer then break end
            self.clock = math.max(self.clock, nextTimer.fireAt)
            if nextTimer.repeating then
                nextTimer.fireAt = self.clock + nextTimer.interval
            else
                nextTimer.isRunning = false
            end
            nextTimer.fn(nextTimer)
        end
        self.clock = target
        -- drop finished timers
        local live = {}
        for _, t in ipairs(self.timers) do if t.isRunning then live[#live + 1] = t end end
        self.timers = live
    end

    function world:runningTimers()
        local n = 0
        for _, t in ipairs(self.timers) do if t.isRunning then n = n + 1 end end
        return n
    end

    ----------------------------------------------------------------------------
    -- Screens and Spaces
    ----------------------------------------------------------------------------

    function world:addScreen(opts)
        local id = opts.id or (#self.screens + 1)
        local screen = { _id = id, _name = opts.name or ("Screen " .. id), _frame = copyRect(opts.frame),
            _uuid = opts.uuid or ("UUID-" .. id) }
        function screen:id() return self._id end
        function screen:name() return self._name end
        function screen:getUUID() return self._uuid end
        function screen:frame() return copyRect(self._frame) end
        function screen:fullFrame() return copyRect(self._frame) end
        function screen:currentMode() return { scale = opts.scale or 2 } end
        self.screens[#self.screens + 1] = screen
        local spaces = opts.spaces or { id * 100 + 1 }
        self.spacesByScreen[screen._uuid] = spaces
        self.activeSpace[screen._uuid] = spaces[1]
        return screen
    end

    local function screenForFrame(frame)
        local best, bestArea = nil, 0
        for _, s in ipairs(world.screens) do
            local a = overlapArea(frame, s._frame)
            if a > bestArea then best, bestArea = s, a end
        end
        return best
    end

    ----------------------------------------------------------------------------
    -- Apps and windows
    ----------------------------------------------------------------------------

    -- Space-level visibility (ignores minimized/hidden): is the window's Space the
    -- active one on its screen?
    function world.isOnActiveSpace(w)
        if w.space == nil then return true end
        for uuid, active in pairs(world.activeSpace) do
            if active == w.space then return true end
            local _ = uuid
        end
        return false
    end

    local function isOnScreen(w)
        if w.dead or w.minimized or w.inactiveTab or w.app.hidden then return false end
        if w.space == nil then return true end
        local screen = screenForFrame(w._frame)
        return screen ~= nil and world.activeSpace[screen._uuid] == w.space
    end
    world.isOnScreen = isOnScreen

    function world:addApp(opts)
        local pid = opts.pid or self.nextPid
        self.nextPid = math.max(self.nextPid, pid) + 1
        local app = { _pid = pid, _name = opts.name or ("App" .. pid), _bundleID = opts.bundleID,
            hidden = opts.hidden or false, wins = {}, menuSelections = {} }
        function app:pid() return self._pid end
        function app:name() return self._name end
        function app:bundleID() return self._bundleID end
        function app:isHidden() return self.hidden end
        function app:isRunning() return true end
        function app:kind() return 1 end
        function app:allWindows()
            local out = {}
            for _, w in ipairs(self.wins) do
                if not w.dead and not w.inactiveTab
                    and (not world.axActiveSpacesOnly or world.isOnActiveSpace(w)) then
                    out[#out + 1] = w
                end
            end
            return out
        end
        function app:visibleWindows()
            local out = {}
            for _, w in ipairs(self:allWindows()) do if not w.minimized then out[#out + 1] = w end end
            return out
        end
        function app:focusedWindow()
            if world.focused and world.focused.app == self then return world.focused end
            return nil
        end
        function app:mainWindow() return self:focusedWindow() or self:allWindows()[1] end
        function app:selectMenuItem(path)
            local item = table.concat(path, " > ")
            self.menuSelections[#self.menuSelections + 1] = item
            if item == "View > Exit Full Screen" then
                for _, w in ipairs(self.wins) do
                    if w.fullscreen and world.isOnActiveSpace(w) then w:setFullScreen(false) end
                end
            end
            return true
        end
        function app:activate() world.frontApp = self; return true end
        self.apps[pid] = app
        self.appList[#self.appList + 1] = app
        if opts.bundleID then self.installed[opts.bundleID] = "/Applications/" .. app._name .. ".app" end
        return app
    end

    local function ax(w, name)
        world.ax = world.ax + 1
        if w.dead then error("AX: window is gone (" .. name .. ")") end
    end

    function world:addWindow(opts)
        local id = opts.id or self.nextWid
        self.nextWid = math.max(self.nextWid, id) + 1
        local w = {
            _id = id, app = opts.app, _title = opts.title or "", _frame = copyRect(opts.frame),
            subroleValue = opts.subrole or "AXStandardWindow", minimized = opts.minimized or false,
            inactiveTab = opts.inactiveTab or false, layer = opts.layer or 0, space = opts.space,
            dead = false, focusCount = 0, raiseCount = 0,
        }
        function w:id() return self._id end                -- local lookup, not an AX round trip
        function w:application() return self.app end      -- by PID, not an AX round trip
        function w:frame() ax(self, "frame"); return copyRect(self._frame) end
        function w:title() ax(self, "title"); return self._title end
        function w:subrole() ax(self, "subrole"); return self.subroleValue end
        function w:isStandard() ax(self, "isStandard"); return self.subroleValue == "AXStandardWindow" end
        function w:isMinimized() ax(self, "isMinimized"); return self.minimized end
        function w:isVisible() ax(self, "isVisible"); return not self.minimized and not self.app.hidden end
        function w:screen() ax(self, "screen"); return screenForFrame(self._frame) end
        function w:focus()
            ax(self, "focus")
            self.focusCount = self.focusCount + 1
            world.focused = self
            world.mru = world.mru or {}
            for i, other in ipairs(world.mru) do if other == self then table.remove(world.mru, i) break end end
            table.insert(world.mru, 1, self)
            world.frontApp = self.app
            return self
        end
        function w:raise() ax(self, "raise"); self.raiseCount = self.raiseCount + 1; return self end
        function w:setFrame(f) ax(self, "setFrame"); self._frame = copyRect(f); return self end
        function w:moveToScreen() return self end
        function w:unminimize() self.minimized = false; return self end
        function w:isFullScreen() ax(self, "isFullScreen"); return self.fullscreen == true end
        -- Fullscreen enter/exit animate (world.fullscreenAnimation s), then a
        -- fullscreen Space is created/removed and becomes/leaves the active one.
        -- With world.strictFullscreenFocus, entering fullscreen is ignored unless the
        -- window is frontmost (the macOS flakiness the layout code guards against).
        function w:setFullScreen(on)
            ax(self, "setFullScreen")
            if on and world.strictFullscreenFocus and world.focused ~= self then
                world.ignoredFullscreen = (world.ignoredFullscreen or 0) + 1
                return self
            end
            world.fullscreenRequests = (world.fullscreenRequests or 0) + 1
            local win = self
            hs.timer.doAfter(world.fullscreenAnimation or 0.5, function()
                local screen = screenForFrame(win._frame)
                local uuid = screen._uuid
                local spaces = world.spacesByScreen[uuid]
                if on and not win.fullscreen then
                    world.nextSpace = (world.nextSpace or 900) + 1
                    local sid = world.nextSpace
                    -- like macOS: the new fullscreen Space goes right after the Space
                    -- the window came from, not at the end
                    local from = win.space or spaces[1]
                    local at = #spaces + 1
                    for i, s in ipairs(spaces) do if s == from then at = i + 1 break end end
                    table.insert(spaces, at, sid)
                    world.spaceTypes = world.spaceTypes or {}
                    world.spaceTypes[sid] = "fullscreen"
                    win.prevSpace, win.space, win.fullscreen = win.space or spaces[1], sid, true
                    world.activeSpace[uuid] = sid
                    world.focused = win
                elseif not on and win.fullscreen then
                    for i, sid in ipairs(spaces) do if sid == win.space then table.remove(spaces, i) break end end
                    world.spaceTypes[win.space] = nil
                    win.space, win.fullscreen = win.prevSpace or spaces[1], false
                    world.activeSpace[uuid] = win.space
                    world.focused = win
                end
            end)
            return self
        end
        w.app.wins[#w.app.wins + 1] = w
        table.insert(self.windows, 1, w) -- newest is frontmost
        return w
    end

    ----------------------------------------------------------------------------
    -- Input and drawing
    ----------------------------------------------------------------------------

    --- Deliver a key event to running event taps (in creation order). Returns true
    --- if a tap consumed it; otherwise runs a matching hotkey, like the real system.
    function world:key(opts)
        local types = hs.eventtap.event.types
        local event = {
            _type = opts.type or types.keyDown,
            _code = opts.code or KEYCODES[opts.key or ""] or -1,
            _chars = opts.chars or (opts.key and #opts.key == 1 and opts.key) or "",
            _flags = opts.flags or {},
            _autorepeat = opts.autorepeat and 1 or 0,
        }
        function event:getType() return self._type end
        function event:getKeyCode() return self._code end
        function event:getCharacters() return self._chars end
        function event:getFlags() return self._flags end
        function event:getProperty(prop)
            if prop == hs.eventtap.event.properties.keyboardEventAutorepeat then return self._autorepeat end
            return 0
        end
        for _, tap in ipairs(self.taps) do
            if tap.running and tap.fn(event) == true then return true end
        end
        if event._type == types.keyDown and opts.key then
            self:press(opts.key)
        end
        return false
    end

    --- Fire the active hotkey bound to `key` (as if pressed, bypassing taps).
    function world:press(key)
        for i = #self.hotkeys, 1, -1 do
            local hk = self.hotkeys[i]
            if not hk.deleted and hk.key == key then
                hk.fn()
                return true
            end
        end
        return false
    end

    --- Click the canvas element with this id (as the user would).
    function world:click(canvas, id)
        assert(canvas._mouseCallback, "canvas has no mouse callback")
        canvas._mouseCallback(canvas, "mouseUp", id, 1, 1)
    end

    --- Find a live canvas that has an element with this id.
    function world:canvasWith(id)
        for _, c in ipairs(self:liveCanvases()) do
            for _, e in ipairs(c.elements) do if e.id == id then return c end end
        end
    end

    function world:liveCanvases()
        local out = {}
        for _, c in ipairs(self.canvases) do
            if not c.deleted then out[#out + 1] = c end
        end
        return out
    end

    ----------------------------------------------------------------------------
    -- The `hs` table
    ----------------------------------------------------------------------------

    local function logger()
        local l = { level = "warning", messages = {} }
        for _, name in ipairs({ "d", "i", "w", "e", "f", "v", "df", "if", "wf", "ef", "vf" }) do
            l[name] = function(...) l.messages[#l.messages + 1] = table.concat({ ... }, " ") end
        end
        function l.setLogLevel(lvl) l.level = lvl end
        function l.getLogLevel() return l.level end
        return l
    end

    world.watchers = {}
    local function stubWatcher()
        return { new = function(fn)
            local w = { fn = fn, isRunning = false }
            world.watchers[#world.watchers + 1] = w
            function w:start() self.isRunning = true; return self end
            function w:stop() self.isRunning = false; return self end
            return w
        end }
    end

    local hs = {}
    hs.logger = { new = function() return logger() end }
    -- world.interfaceStyle = false simulates light mode (real hs returns nil)
    hs.host = { interfaceStyle = function()
        if world.interfaceStyle == false then return nil end
        return world.interfaceStyle or "Dark"
    end }
    hs.accessibilityState = function() return true end
    hs.alert = {
        show = function(msg) world.alerts[#world.alerts + 1] = msg; return "alert-" .. #world.alerts end,
        closeSpecific = function() end,
    }
    hs.execute = function(cmd) world.lastExecute = cmd; return world.executeResult, true end
    hs.geometry = { rect = function(x, y, w, h) return { x = x, y = y, w = w, h = h } end }
    hs.keycodes = { map = {} }
    for name, code in pairs(KEYCODES) do hs.keycodes.map[name] = code end

    hs.timer = {
        doAfter = function(sec, fn) return newTimer(sec, fn, false):start() end,
        doEvery = function(sec, fn) return newTimer(sec, fn, true):start() end,
        new = function(interval, fn) return newTimer(interval, fn, true) end,
        secondsSinceEpoch = function() return world.clock end,
        absoluteTime = function() return math.floor(world.clock * 1e9) end,
        usleep = function() end,
    }

    hs.drawing = {
        getTextDrawingSize = function(text, style)
            world.textMeasures = world.textMeasures + 1
            -- As strict as Hammerspoon: `font` must be a font NAME (string), with
            -- `size` alongside it ("hs.canvas:textFont must be a string").
            if type(style) == "table" and style.font ~= nil and type(style.font) ~= "string" then
                error("hs.canvas:textFont must be a string", 2)
            end
            local size = (type(style) == "table" and style.size) or 14
            local chars = utf8.len(text)
            if not chars then
                world.invalidUtf8 = (world.invalidUtf8 or 0) + 1
                chars = #text
            end
            return { w = chars * size * 0.5, h = size * 1.2 }
        end,
    }

    hs.canvas = {
        windowLevels = { overlay = 102 },
        windowBehaviors = { canJoinAllSpaces = 1, stationary = 16 },
        new = function(frame)
            local c = { _frame = copyRect(frame), elements = {}, visible = false, deleted = false }
            function c:level(l) if l then self._level = l end; return self end
            function c:alpha(a) if a then self._alpha = a end; return self end
            function c:show() self.visible = true; self.showCount = (self.showCount or 0) + 1; return self end
            function c:elementCount() return #self.elements end
            function c:elementAttribute(index, key, value)
                if value == nil then return self.elements[index][key] end
                self.elements[index][key] = value
                return self
            end
            function c:hide() self.visible = false; return self end
            function c:delete() self.deleted = true; self.visible = false end
            c._alpha = 1.0
            function c:frame(f) if f then self._frame = copyRect(f); return self end; return self._frame end
            function c:appendElements(...)
                for _, e in ipairs({ ... }) do self.elements[#self.elements + 1] = e end
                return self
            end
            function c:replaceElements(defs) self.elements = defs; return self end
            function c:behaviorByLabels() return self end
            function c:clickActivating() return self end
            function c:mouseCallback(fn) self._mouseCallback = fn; return self end
            function c:imageFromCanvas()
                local image = { canvasImage = true }
                function image:template(on) self.isTemplate = on; return self end
                return image
            end
            function c:clickPassthrough() return self end
            world.canvases[#world.canvases + 1] = c
            return c
        end,
    }

    hs.screen = {
        allScreens = function() return world.screens end,
        mainScreen = function() return world.screens[1] end,
        find = function(hint)
            if type(hint) == "number" then
                for _, s in ipairs(world.screens) do if s._id == hint then return s end end
                return nil
            elseif type(hint) == "string" then
                for _, s in ipairs(world.screens) do if s._name == hint then return s end end
                return nil
            elseif type(hint) == "table" then
                return screenForFrame(hint)
            end
        end,
        watcher = stubWatcher(),
    }

    hs.application = {
        applicationForPID = function(pid) return world.apps[pid] end,
        frontmostApplication = function() return world.frontApp or (world.focused and world.focused.app) end,
        runningApplications = function() return world.appList end,
        get = function(hint)
            for _, a in ipairs(world.appList) do
                if a._bundleID == hint or a._name == hint then return a end
            end
            if hint == "com.apple.dock" then return world.dock end
        end,
        pathForBundleID = function(bid) return world.installed[bid] end,
        infoForBundlePath = function(path) return world.bundleInfo and world.bundleInfo[path] end,
        watcher = { new = stubWatcher().new, terminated = 2, launched = 1, activated = 5 },
        launchOrFocus = function(name) world.launched[#world.launched + 1] = name; return true end,
    }

    hs.window = {
        animationDuration = 0.2,
        list = function(all)
            assert(all == true, "spoons must request the full on-screen list: hs.window.list(true)")
            local out = {}
            for _, w in ipairs(world.windows) do
                if isOnScreen(w) then
                    out[#out + 1] = { kCGWindowOwnerPID = w.app._pid, kCGWindowNumber = w._id,
                        kCGWindowLayer = w.layer, kCGWindowIsOnscreen = true }
                end
            end
            for _, entry in ipairs(world.extraWindowList) do out[#out + 1] = entry end
            if world.mc.windows then -- Mission Control's full-screen window (macOS 15)
                out[#out + 1] = { kCGWindowOwnerPID = world.dock._pid, kCGWindowOwnerName = "Dock",
                    kCGWindowNumber = 1, kCGWindowLayer = 18, kCGWindowIsOnscreen = true }
            end
            return out
        end,
        frontmostWindow = function() return world.focused end,
        orderedWindows = function()
            local out = {}
            for _, w in ipairs(world.windows) do if isOnScreen(w) then out[#out + 1] = w end end
            if world.focused then -- the focused window is frontmost
                for i, w in ipairs(out) do
                    if w == world.focused then table.remove(out, i); table.insert(out, 1, w); break end
                end
            end
            return out
        end,
        focusedWindow = function() return world.focused end,
        allWindows = function()
            local out = {}
            for _, a in ipairs(world.appList) do
                for _, w in ipairs(a:allWindows()) do out[#out + 1] = w end
            end
            return out
        end,
        filter = {},
    }
    setmetatable(hs.window.filter, { __index = function(_, k)
        if k == "defaultCurrentSpace" then
            return { getWindows = function()
                if world.filterWindows then return world.filterWindows end
                return hs.window.allWindows()
            end }
        end
    end })

    -- Show Space `sid` on its screen, the way macOS does after any switch. Returns
    -- false if no screen has that Space.
    local function switchSpace(sid)
        for uuid, spaces in pairs(world.spacesByScreen) do
            for _, s in ipairs(spaces) do
                if s == sid then
                    world.activeSpace[uuid] = sid
                    -- macOS puts its own most-recently-used window on that Space in
                    -- front a moment after the switch, possibly over ours.
                    -- The window is chosen at switch time (its most recently used
                    -- window there), so a focus we set in between can be overridden.
                    if world.macosRefocusDelay then
                        local target
                        for _, w in ipairs(world.mru or {}) do
                            if w.space == sid and w ~= world.focused then target = w break end
                        end
                        if target then
                            hs.timer.doAfter(world.macosRefocusDelay, function()
                                if world.activeSpace[uuid] ~= sid then return end
                                if world.focused ~= target then
                                    world.macosRefocuses = (world.macosRefocuses or 0) + 1
                                end
                                world.focused = target
                            end)
                        end
                    end
                    return true
                end
            end
        end
        return false
    end

    ----------------------------------------------------------------------------
    -- Mission Control (owned by the Dock, driven through AX like on macOS 15)
    ----------------------------------------------------------------------------

    world.dock = { _pid = 1, _bundleID = "com.apple.dock", _name = "Dock" }
    function world.dock:pid() return self._pid end
    function world.dock:bundleID() return self._bundleID end
    function world.dock:name() return self._name end

    local function mcOpen()
        local mc = world.mc
        mc.generation = mc.generation + 1
        local gen = mc.generation
        mc.windows, mc.openedAt, mc.opens = true, world.clock, mc.opens + 1
        hs.timer.doAfter(world.mcAxDelay, function()
            if mc.generation == gen then mc.ax = true end
        end)
    end

    -- Close: the AX tree goes `axFor` seconds in, the Space changes (if a click chose
    -- one) at the end of the animation, and the windows go just after.
    local function mcClose(axFor, toSpace)
        local mc = world.mc
        mc.generation = mc.generation + 1
        local gen = mc.generation
        local d = world.mcCloseAnimation
        if axFor <= 0 then mc.ax = false else
            hs.timer.doAfter(axFor, function() if mc.generation == gen then mc.ax = false end end)
        end
        hs.timer.doAfter(d, function()
            if mc.generation == gen and toSpace then switchSpace(toSpace) end
        end)
        hs.timer.doAfter(d + 0.01, function()
            if mc.generation == gen then mc.windows, mc.closedAt = false, world.clock end
        end)
    end

    local function mcClick(sid)
        local mc = world.mc
        if not mc.ax then return false end -- stale button: Mission Control has gone
        mc.clicks, mc.lastClickAfter = mc.clicks + 1, world.clock - mc.openedAt
        local early = mc.lastClickAfter < world.mcOpenAnimation - 1e-9
        if early then mc.earlyClicks = mc.earlyClicks + 1 end
        mcClose(world.mcCloseAnimation - 0.01, (not early) and sid or nil)
        return true
    end

    local function axElement(attrs, kids, onPress)
        local el = { attrs = attrs or {}, kids = kids or {} }
        function el:attributeValue(name)
            if name == "AXChildren" then return self.kids end
            return self.attrs[name]
        end
        function el:performAction(action)
            if action == "AXPress" and onPress and onPress() then return self end
            return nil, "action failed"
        end
        return el
    end

    hs.axuielement = {
        applicationElement = function(app)
            assert(app ~= nil, "applicationElement needs an application")
            if app ~= world.dock or not world.mc.ax then
                return axElement({}, { axElement({ AXIdentifier = "dock-items" }) })
            end
            world.mc.axReads = (world.mc.axReads or 0) + 1
            local displays = {}
            for _, s in ipairs(world.screens) do
                local buttons = {}
                for _, sid in ipairs(world.spacesByScreen[s._uuid] or {}) do
                    buttons[#buttons + 1] = axElement({ AXDescription = "Space " .. sid }, {}, function() return mcClick(sid) end)
                end
                local bar = axElement({ AXIdentifier = "mc.spaces" }, {
                    axElement({ AXIdentifier = "mc.spaces.list" }, buttons),
                    axElement({ AXIdentifier = "mc.spaces.add" }),
                })
                displays[#displays + 1] = axElement({ AXIdentifier = "mc.display", AXDisplayID = s._id },
                    { axElement({ AXIdentifier = "mc.windows" }), bar })
            end
            return axElement({}, { axElement({ AXIdentifier = "mc" }, displays) })
        end,
    }

    hs.spaces = {
        toggleMissionControl = function()
            local mc = world.mc
            mc.toggles = mc.toggles + 1
            if mc.windows and not mc.ax then mc.toggledMidAnimation = mc.toggledMidAnimation + 1 end
            if mc.windows then mcClose(0, nil) else mcOpen() end
        end,
        screensHaveSeparateSpaces = function() return true end,
        focusedSpace = function()
            local front = world.focused and screenForFrame(world.focused._frame) or world.screens[1]
            return front and world.activeSpace[front._uuid]
        end,
        allSpaces = function() return world.spacesByScreen end,
        activeSpaceOnScreen = function(screen)
            screen = screen or world.screens[1]
            if type(screen) == "string" then return world.activeSpace[screen] end
            return world.activeSpace[screen._uuid]
        end,
        spacesForScreen = function(screen) return world.spacesByScreen[(screen or world.screens[1])._uuid] end,
        -- Hammerspoon 1's blocking switch: returns once it has clicked (instant here).
        gotoSpace = function(sid)
            world.gotoCalls = (world.gotoCalls or 0) + 1
            if switchSpace(sid) then return true end
            error("no such space " .. tostring(sid))
        end,
        windowSpaces = function(w)
            if w.space then return { w.space } end
            local screen = screenForFrame(w._frame)
            return { screen and world.activeSpace[screen._uuid] }
        end,
        spaceType = function(sid) return (world.spaceTypes and world.spaceTypes[sid]) or "user" end,
        moveWindowToSpace = function(w, sid) w.space = sid; return true end,
        windowsForSpace = function(sid)
            local ids = {}
            for _, w in ipairs(world.windows) do if w.space == sid then ids[#ids + 1] = w._id end end
            return ids
        end,
        spaceDisplay = function(sid)
            for uuid, spaces in pairs(world.spacesByScreen) do
                for _, s in ipairs(spaces) do if s == sid then return uuid end end
            end
            return world.screens[1] and world.screens[1]._uuid
        end,
        watcher = stubWatcher(),
    }

    world.modals = {}
    hs.hotkey = {
        bind = function(mods, key, fn)
            local hk = { mods = mods, key = key, fn = fn, deleted = false }
            function hk:delete() self.deleted = true end
            function hk:enable() return self end
            function hk:disable() return self end
            world.hotkeys[#world.hotkeys + 1] = hk
            return hk
        end,
        -- Modal: tests press a bound key with world:pressModal(key).
        modal = { new = function()
            local m = { bindings = {}, active = false, deleted = false }
            function m:bind(_, key, pressed) self.bindings[key] = pressed; return self end
            function m:enter() self.active = true; world.activeModal = self; return self end
            function m:exit()
                self.active = false
                if world.activeModal == self then world.activeModal = nil end
                return self
            end
            function m:delete() self:exit(); self.deleted = true end
            world.modals[#world.modals + 1] = m
            return m
        end },
    }
    function world:pressModal(key)
        local modal = self.activeModal
        if not modal then error("no modal is active") end
        local fn = modal.bindings[key]
        if not fn then error("modal has no binding for " .. key) end
        fn()
    end

    hs.eventtap = {
        event = {
            types = { keyDown = 10, keyUp = 11, flagsChanged = 12 },
            properties = { keyboardEventAutorepeat = 8 },
        },
        new = function(types, fn)
            local tap = { types = types, fn = fn, running = false }
            function tap:start() self.running = true; return self end
            function tap:stop() self.running = false; return self end
            function tap:isEnabled() return self.running end
            world.taps[#world.taps + 1] = tap
            return tap
        end,
        keyStroke = function() end,
    }

    hs.notify = {
        defaultNotificationSound = "default",
        new = function(_, attrs)
            local n = { attrs = attrs }
            function n:send() world.notifications[#world.notifications + 1] = self; return self end
            function n:withdraw() self.withdrawn = true; return self end
            return n
        end,
    }

    hs.task = { new = function() return { start = function(self) return self end } end }

    hs.pasteboard = { setContents = function(text) world.clipboard = text; return true end }

    -- hs.styledtext: runs of text with attributes; `..` joins, getString() reads.
    local styledMT = {}
    styledMT.__index = styledMT
    styledMT.__concat = function(a, b)
        local runs = {}
        for _, r in ipairs(type(a) == "table" and a.runs or { { text = tostring(a), attrs = {} } }) do runs[#runs + 1] = r end
        for _, r in ipairs(type(b) == "table" and b.runs or { { text = tostring(b), attrs = {} } }) do runs[#runs + 1] = r end
        return setmetatable({ runs = runs }, styledMT)
    end
    function styledMT:getString()
        local parts = {}
        for _, r in ipairs(self.runs) do parts[#parts + 1] = r.text end
        return table.concat(parts)
    end
    hs.styledtext = { new = function(text, attrs)
        return setmetatable({ runs = { { text = text, attrs = attrs or {} } } }, styledMT)
    end }

    local json = require("json")
    hs.json = { encode = json.encode, decode = json.decode }
    hs.hash = { SHA256 = function(data)
        local h = 0
        for i = 1, #data do h = (h * 31 + data:byte(i)) % 4294967296 end
        return string.format("%08x-%d", h, #data)
    end }

    -- hs.task: commands are answered by world.commands[<basename of path>](args, task)
    -- returning exitCode, stdout, stderr; callbacks run on the next timer tick.
    -- Long-running tasks (world.services[<basename>](task) is set) keep running: tests
    -- read what was written to them in task.input, call task:emit(stdout) to stream
    -- output and task:exit(code) to end them.
    world.tasks, world.commands, world.services = {}, {}, {}
    hs.task = { new = function(path, callback, streamOrArgs, maybeArgs)
        local stream, args = nil, streamOrArgs
        if type(streamOrArgs) == "function" then stream, args = streamOrArgs, maybeArgs end
        local task = { path = path, args = args or {}, callback = callback, stream = stream, input = {}, running = false }
        -- Like Hammerspoon: input is written on a later turn, and a newer setInput()
        -- before then replaces it (hs.task keeps one pending input).
        function task:setInput(data)
            if not self.running then error("task is not running") end
            self.pendingInput = data
            if not self.writeScheduled then
                self.writeScheduled = true
                hs.timer.doAfter(0, function()
                    self.writeScheduled = false
                    if self.pendingInput and self.running then self.input[#self.input + 1] = self.pendingInput end
                    self.pendingInput = nil
                end)
            end
            return self
        end
        function task:isRunning() return self.running end
        function task:emit(stdout, stderr)
            if self.running and self.stream then self.stream(self, stdout or "", stderr or "") end
        end
        function task:exit(code)
            if not self.running then return end
            self.running = false
            if self.callback then self.callback(code or 0, "", "") end
        end
        function task:terminate()
            self.terminated = true
            self:exit(15)
            return self
        end
        function task:start()
            world.tasks[#world.tasks + 1] = self
            local name = path:match("([^/]+)$")
            if world.services[name] then
                self.running = true
                world.services[name](self)
                return self
            end
            local handler = world.commands[name]
            hs.timer.doAfter(0, function()
                local code, out, err = 0, "", ""
                if handler then code, out, err = handler(self.args, self) end
                if self.callback then self.callback(code or 0, out or "", err or "") end
            end)
            return self
        end
        return task
    end }

    world.openedURLs, world.sounds, world.launched = {}, 0, {}
    hs.urlevent = {
        openURL = function(url) world.openedURLs[#world.openedURLs + 1] = url; return true end,
        openURLWithBundle = function(url, bid) world.openedURLs[#world.openedURLs + 1] = url .. " @" .. bid; return true end,
    }
    hs.sound = { getByName = function() return { play = function() world.sounds = world.sounds + 1 end } end }

    world.menubars = {}
    hs.menubar = { new = function()
        local m = { title = nil, deleted = false }
        function m:setTitle(t) self.title = t; return self end
        function m:setIcon(i, template) self.icon, self.template = i, template; return self end
        function m:setMenu(fn) self.menuFn = fn; return self end
        function m:setTooltip(t) self.tooltip = t; return self end
        function m:delete() self.deleted = true end
        function m:frame() return { x = 3000, y = 0, w = 120, h = 24 } end
        function m:popupMenu(point) self.poppedAt = point; return self end
        function m:menu() return type(self.menuFn) == "function" and self.menuFn() or self.menuFn end
        world.menubars[#world.menubars + 1] = m
        return m
    end }
    hs.console = { clearConsole = function() end }
    hs.caffeinate = { watcher = { new = stubWatcher().new, systemDidWake = 1, screensDidUnlock = 2, screensDidWake = 3,
        screensDidSleep = 4, systemWillSleep = 5, screensDidLock = 6 } }
    -- Load spoons the way Hammerspoon does, so init.lua itself can run under the mock.
    _G.spoon = {}
    hs.loadSpoon = function(name)
        _G.spoon[name] = dofile((ROOT or ".") .. "/Spoons/" .. name .. ".spoon/init.lua")
        return _G.spoon[name]
    end
    package.preload["hs.ipc"] = function() return {} end

    hs.spoons = {
        bindHotkeysToSpec = function(spec, mapping)
            for name, map in pairs(mapping) do
                hs.hotkey.bind(map[1], map[2], spec[name])
            end
        end,
    }

    -- Sandbox HOME so nothing under test touches the real ~/Library (e.g. the
    -- Meetings helper's build stamp, which would force a rebuild + new prompt).
    world.home = os.tmpname()
    os.remove(world.home)
    os.execute("mkdir -p '" .. world.home .. "'")
    M.realGetenv = M.realGetenv or os.getenv
    os.getenv = function(name) -- luacheck: ignore 122 (sandboxing HOME on purpose)
        if name == "HOME" then return world.home end
        return M.realGetenv(name)
    end

    _G.hs = hs
    world.hs = hs
    return world
end

return M
