--- Shared window enumeration for WindowCycle and WindowQuickJump.
---
--- SOURCE OF TRUTH: shared/windows.lua. Spoons ship as self-contained zips, so each
--- one carries its own copy as `windows.lua`. After editing this file run
--- `scripts/sync-shared.sh`; the test suite (and CI) fails if a copy drifts.
---
--- Speed: every hs.window method is an Accessibility (AX) round trip into the
--- owning app, and a busy app (a browser, an IDE mid-build) can take milliseconds
--- per call. So each window is read once into a plain record, and sorting and
--- screen matching run on those records with no further AX calls.

local M = {}

local MIN_WINDOW_SIZE = 8      -- ignore tiny utility/HUD windows (px)
local POSITION_TOLERANCE = 10  -- X band width (px) for left-to-right column grouping

-- Highest window-server layer that holds app windows: normal (0), floating (3) and
-- modal-panel (8) windows sit below the Dock (20); the Dock, menu bar, status items,
-- popups and overlays sit above it. Keeps AX calls to apps that own real windows.
local MAX_APP_WINDOW_LAYER = 19

--------------------------------------------------------------------------------
-- Enumeration
--------------------------------------------------------------------------------

-- On-screen window IDs grouped by owning PID, read live from the window server
-- (CGWindowList via hs.window.list; no AX). Returns nil if unavailable.
--
-- We deliberately don't use hs.window.filter: it caches each window's "in current
-- Space" flag and refreshes it only on certain AX events. Apps with native macOS
-- tabs (e.g. Ghostty with `macos-titlebar-style = tabs`) keep one NSWindow per tab
-- and swap which one is on screen when you switch tabs without emitting those
-- events, so the filter ends up holding the hidden tab and missing the visible one.
local function onScreenIdsByPid()
    if type(hs.window.list) ~= "function" then return nil end
    local ok, list = pcall(hs.window.list, true) -- true = the full on-screen list
    if not ok or type(list) ~= "table" then return nil end

    local idsByPid = {}
    for _, info in ipairs(list) do
        local pid, id, layer = info.kCGWindowOwnerPID, info.kCGWindowNumber, info.kCGWindowLayer
        if pid and id and type(layer) == "number" and layer >= 0 and layer <= MAX_APP_WINDOW_LAYER then
            idsByPid[pid] = idsByPid[pid] or {}
            idsByPid[pid][id] = true
        end
    end
    return idsByPid
end

-- Candidate hs.window objects, plus whether they came from the live on-screen list.
local function candidateWindows()
    local idsByPid = onScreenIdsByPid()
    if idsByPid then
        local windows = {}
        for pid, ids in pairs(idsByPid) do
            local ok, appWindows = pcall(function()
                local app = hs.application.applicationForPID(pid)
                return app and app:allWindows()
            end)
            if ok and appWindows then
                for _, window in ipairs(appWindows) do
                    if ids[window:id()] then
                        windows[#windows + 1] = window
                    end
                end
            end
        end
        return windows, true
    end

    -- Old Hammerspoon without hs.window.list: fall back to the (cached) filter.
    local filter = hs.window.filter and hs.window.filter.defaultCurrentSpace
    return (filter and filter:getWindows()) or {}, false
end

--------------------------------------------------------------------------------
-- Records
--------------------------------------------------------------------------------

local function composeLabel(appName, title)
    if #appName > 0 and #title > 0 then
        return appName .. ": " .. title
    elseif #appName > 0 then
        return appName
    elseif #title > 0 then
        return title
    end
    return "Window"
end

-- "App: Title" for a record. The title is the one attribute we read lazily: the
-- badge overlay needs it for every window, but cycling only needs it to break
-- ties between windows at the same position, so it isn't paid for up front.
function M.label(rec)
    if not rec.label then
        local ok, title = pcall(function() return rec.window:title() end)
        rec.label = composeLabel(rec.appName or "", (ok and title) or "")
    end
    return rec.label
end

-- Read a window's attributes once (3 AX calls: subrole, position, size; plus one
-- more for minimized-state on the fallback path). Returns nil for windows that
-- aren't regular app windows, or that died while being read.
local function snapshot(window, fromLiveList)
    local ok, rec = pcall(function()
        if not window:isStandard() then return nil end

        local app = window:application()
        -- The window server's on-screen list already excludes minimized windows
        -- and hidden apps; only the cached-filter fallback needs to check.
        if not fromLiveList and (window:isMinimized() or (app and app:isHidden())) then
            return nil
        end

        local f = window:frame()
        if not f or f.w < MIN_WINDOW_SIZE or f.h < MIN_WINDOW_SIZE then return nil end

        return {
            window = window,
            id = window:id(),
            appName = (app and app:name()) or "",
            frame = { x = f.x, y = f.y, w = f.w, h = f.h },
            -- Quantized X band so a column sorts top-to-bottom. A fixed band keeps
            -- the comparator transitive; a plain |dx| > tolerance test is NOT, and
            -- can make table.sort raise "invalid order function for sorting".
            band = math.floor(f.x / POSITION_TOLERANCE),
        }
    end)
    return ok and rec or nil
end

local function compareRecords(a, b)
    -- table.sort can compare an element with itself (the pivot); without this
    -- that falls through to the label tie-break and costs an AX title read.
    if a == b then return false end
    if a.band ~= b.band then return a.band < b.band end
    if a.frame.y ~= b.frame.y then return a.frame.y < b.frame.y end
    local labelA, labelB = M.label(a), M.label(b)
    if labelA ~= labelB then return labelA < labelB end
    return (a.id or 0) < (b.id or 0) -- final tiebreak for a fully stable order
end

--------------------------------------------------------------------------------
-- Public API
--------------------------------------------------------------------------------

--- Records for the regular app windows on each of `screens` (in its current
--- Space), in one window-server pass. Returns a list with one entry per screen, in
--- the order given: { screen = <hs.screen>, windows = { <record>, ... } }, each
--- screen's windows sorted left-to-right by column, then top-to-bottom.
---
--- A record has `window` (hs.window), `id`, `appName`, `frame`
--- ({x, y, w, h}) and `band`; get its "App: Title" text with M.label(rec).
function M.windowsByScreen(screens)
    local groups, byId = {}, {}
    for i, screen in ipairs(screens or {}) do
        local ok, id = pcall(function() return screen:id() end)
        groups[i] = { screen = screen, windows = {} }
        if ok and id ~= nil then byId[id] = groups[i] end
    end
    if #groups == 0 then return groups end

    local windows, fromLiveList = candidateWindows()
    for _, window in ipairs(windows) do
        local rec = snapshot(window, fromLiveList)
        if rec then
            -- Same rule as hs.window:screen() (largest overlap), but on the frame we
            -- already have instead of another AX round trip.
            local okScreen, onScreen = pcall(hs.screen.find, rec.frame)
            local group = okScreen and onScreen and byId[onScreen:id()]
            if group then
                group.windows[#group.windows + 1] = rec
            end
        end
    end

    for _, group in ipairs(groups) do
        table.sort(group.windows, compareRecords)
    end
    return groups
end

--- Records for the regular app windows on `screen` in its current Space, sorted
--- left-to-right by column, then top-to-bottom (see M.windowsByScreen).
function M.currentSpaceWindows(screen)
    if not screen then return {} end
    local groups = M.windowsByScreen({ screen })
    return groups[1] and groups[1].windows or {}
end

--- All screens with the focused one first, then the rest left-to-right,
--- top-to-bottom (so the screen you're on always gets the shortest labels).
function M.screensFocusedFirst()
    local focused = M.focusedScreen()
    local focusedId = focused and focused:id()
    local others = {}
    for _, screen in ipairs(hs.screen.allScreens() or {}) do
        if screen:id() ~= focusedId then others[#others + 1] = screen end
    end
    table.sort(others, function(a, b)
        local fa, fb = a:frame(), b:frame()
        if fa.x ~= fb.x then return fa.x < fb.x end
        return fa.y < fb.y
    end)
    local out = { focused }
    for _, screen in ipairs(others) do out[#out + 1] = screen end
    return out
end

--- The screen holding the frontmost window, else the main screen.
function M.focusedScreen()
    local ok, screen = pcall(function()
        local front = hs.window.frontmostWindow()
        return front and front:screen()
    end)
    return (ok and screen) or hs.screen.mainScreen()
end

--- Whether a window is still a regular, visible app window (checked right before
--- focusing a window picked from an earlier snapshot).
function M.isUsable(window)
    if not window then return false end
    local ok, usable = pcall(function()
        if not (window:isStandard() and not window:isMinimized()) then return false end
        local app = window:application()
        return not (app and app:isHidden())
    end)
    return ok and usable == true
end

--- The ID of a window, or nil if it has gone away.
function M.id(window)
    if not window then return nil end
    local ok, id = pcall(function() return window:id() end)
    return ok and id or nil
end

return M
