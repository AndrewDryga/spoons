--- Non-blocking Space switching through Mission Control, shared by WindowCycle and
--- WindowManager.
---
--- SOURCE OF TRUTH: shared/spaces.lua. Spoons ship as self-contained zips, so each
--- one that switches Spaces carries its own copy as `spaces.lua`. After editing this
--- file run `scripts/sync-shared.sh`; the test suite (and CI) fails if a copy drifts.
---
--- Why not hs.spaces.gotoSpace: it opens Mission Control, then busy-waits a fixed
--- hs.spaces.MCwaitTime (0.3 s) ON THE MAIN THREAD before clicking the target in the
--- Spaces bar, so every hotkey, event tap and timer freezes for ~0.5 s per switch.
--- This makes the same click without blocking, and reports back once the screen
--- shows the target Space and Mission Control has gone. Measured on macOS 15: the
--- switch lands at ~600 ms instead of ~800 ms, and the main thread is blocked for
--- at most ~100 ms (the first Accessibility read, while the Dock builds Mission
--- Control's UI) instead of ~520 ms.
---
--- Why it still waits before clicking: Mission Control's buttons exist 40-200 ms
--- after it starts opening, but it ignores clicks until its opening animation is
--- over (~265 ms on the machine measured); an early click closes it on the current
--- Space. Nothing observable marks the end of that animation (buttons and window
--- thumbnails report their final frames from the first read, and its windows are
--- always fully opaque), so the click waits until the bar is ready AND `settle`
--- seconds have passed since opening. If a click still doesn't switch, the switch
--- falls back to hs.spaces.gotoSpace.

local M = {}

M.DEFAULT_SETTLE = 0.35 -- s from opening Mission Control to clicking (its opening animation ran ~0.265 s)

local POLL = 0.02          -- s between checks
local IDLE_TIMEOUT = 2.0   -- s to wait for another switch, or a closing Mission Control
local BAR_TIMEOUT = 1.5    -- s to wait for the Spaces bar after opening Mission Control
local ARRIVE_TIMEOUT = 1.5 -- s to wait for the Space to change after clicking
local CLOSE_TIMEOUT = 1.0  -- s to wait for Mission Control to finish closing
local STALE_LOCK = 6.0     -- s after which a switch that never finished stops blocking others

-- Mission Control's UI belongs to the Dock (macOS 15) or to WindowManager (macOS 27,
-- per Hammerspoon 2). Its full-screen windows are on layer 18 (macOS 15) or 14 and
-- 19 (macOS 27); the Dock's own, always-present window is on layer 20.
local MC_BUNDLE_IDS = { "com.apple.dock", "com.apple.WindowManager" }
local MC_OWNERS = { Dock = true, WindowManager = true }
local MC_LAYERS = { [14] = true, [18] = true, [19] = true }

-- Only one switch may drive Mission Control at a time. Every spoon that vendors this
-- file runs in the same Lua state, so the copies share the lock through package.loaded.
local LOCK_KEY = "spoons.shared.spaces.lock"
local function lock()
    local l = package.loaded[LOCK_KEY]
    if type(l) ~= "table" then
        l = {}
        package.loaded[LOCK_KEY] = l
    end
    return l
end

local function now() return hs.timer.secondsSinceEpoch() end

local function lockFree()
    local l = lock()
    return l.owner == nil or l.owner.done or (now() - (l.since or 0)) > STALE_LOCK
end

--------------------------------------------------------------------------------
-- Mission Control state
--------------------------------------------------------------------------------

local function attr(el, name)
    local ok, value = pcall(el.attributeValue, el, name)
    if ok then return value end
    return nil
end

local function children(el) return attr(el, "AXChildren") or {} end
local function identifier(el) return attr(el, "AXIdentifier") end

local function childWithId(el, id)
    for _, child in ipairs(children(el)) do
        if identifier(child) == id then return child end
    end
    return nil
end

-- Mission Control's per-display groups ("mc.display"); empty while it's closed.
local function displayGroups()
    if not (hs.axuielement and hs.axuielement.applicationElement) then return {} end
    for _, bundleID in ipairs(MC_BUNDLE_IDS) do
        local app = hs.application.get(bundleID)
        local ok, root = false, nil
        if app then ok, root = pcall(hs.axuielement.applicationElement, app) end
        if ok and root then
            local groups = {}
            for _, child in ipairs(children(root)) do
                local id = identifier(child)
                if id == "mc.display" then
                    groups[#groups + 1] = child
                elseif id == "mc" then
                    for _, group in ipairs(children(child)) do
                        if identifier(group) == "mc.display" then groups[#groups + 1] = group end
                    end
                end
            end
            if #groups > 0 then return groups end
        end
    end
    return {}
end

-- Mission Control's own windows are on screen (opening, open, or still closing).
local function windowsOnScreen()
    if type(hs.window.list) ~= "function" then return false end
    local ok, list = pcall(hs.window.list, true)
    if not ok or type(list) ~= "table" then return false end
    for _, info in ipairs(list) do
        if MC_OWNERS[info.kCGWindowOwnerName] and MC_LAYERS[info.kCGWindowLayer] then return true end
    end
    return false
end

-- Fully closed: no UI and no windows. Its Accessibility tree goes 150-450 ms before
-- its windows finish animating away, and toggling Mission Control in that gap can
-- leave a display black (Hammerspoon 2's notes), so both are checked.
local function isClosed()
    return #displayGroups() == 0 and not windowsOnScreen()
end

local function separateSpaces()
    if hs.spaces.screensHaveSeparateSpaces then
        local ok, separate = pcall(hs.spaces.screensHaveSeparateSpaces)
        if ok then return separate ~= false end
    end
    return true
end

-- The Spaces bar buttons for a display, once the bar lists all `expected` Spaces.
local function spaceButtons(displayId, expected)
    local groups = displayGroups()
    local group
    for _, g in ipairs(groups) do
        if attr(g, "AXDisplayID") == displayId then group = g; break end
    end
    -- With "Displays have separate Spaces" off there is one shared bar.
    if not group and not separateSpaces() then group = groups[1] end
    if not group then return nil end
    local bar = childWithId(group, "mc.spaces")
    local list = bar and childWithId(bar, "mc.spaces.list")
    local buttons = list and children(list)
    if buttons and #buttons == expected then return buttons end
    return nil
end

local function screenForSpace(spaceId)
    local ok, uuid = pcall(hs.spaces.spaceDisplay, spaceId)
    if not (ok and uuid) then return nil end
    for _, screen in ipairs(hs.screen.allScreens()) do
        if screen:getUUID() == uuid then return screen end
    end
    return nil
end

--------------------------------------------------------------------------------
-- API
--------------------------------------------------------------------------------

--- True while a switch (from any spoon) is driving Mission Control.
function M.busy()
    return not lockFree()
end

--- Switch to `spaceId` without blocking the main thread.
---
--- `callback(ok, info)` runs once the screen shows the Space and Mission Control has
--- gone, or with ok = false and `info.error`. `info.method` is "fast" (this module's
--- click), "classic" (fell back to hs.spaces.gotoSpace) or "already"; `info.ms` is
--- the time from the call; `info.detail` says why it fell back.
---
--- opts (all optional):
---   screen - the display that owns the Space (default: looked up from the Space)
---   fast   - false to always use hs.spaces.gotoSpace (default true)
---   settle - seconds from opening Mission Control to clicking (default DEFAULT_SETTLE)
---   log    - function(fmt, ...) for debug output
---
--- Returns a handle; `handle.cancel()` drops the callback. A switch that has already
--- opened Mission Control still finishes its click, so Mission Control is never left
--- open; M.busy() stays true until it has.
function M.switchTo(spaceId, opts, callback)
    opts = opts or {}
    local log = opts.log or function() end
    local settle = tonumber(opts.settle) or M.DEFAULT_SETTLE
    local fast = opts.fast ~= false

    local req = { startedAt = now() }
    local handle = {}

    local function after(seconds, fn)
        req.timer = hs.timer.doAfter(seconds, function()
            req.timer = nil
            if not req.done then fn() end
        end)
    end

    -- Check `cond` now and every POLL until it holds or `timeout` passes, then onDone(held).
    local function poll(cond, timeout, onDone)
        local deadline = now() + timeout
        local function step()
            local ok, held = pcall(cond)
            if ok and held then return onDone(true) end
            if now() >= deadline then return onDone(false) end
            after(POLL, step)
        end
        step()
    end

    local function finish(ok, info)
        if req.timer then req.timer:stop(); req.timer = nil end
        local l = lock()
        if l.owner == req then l.owner, l.since = nil, nil end
        if req.done then return end
        req.done = true
        info.ms = (now() - req.startedAt) * 1000
        if ok then
            log("space switch -> %s: %s in %.0f ms%s", tostring(spaceId), info.method, info.ms,
                info.detail and (" (" .. info.detail .. ")") or "")
        else
            log("space switch -> %s failed after %.0f ms: %s", tostring(spaceId), info.ms, tostring(info.error))
        end
        if callback and not req.cancelled then callback(ok, info) end
    end

    function handle.cancel()
        req.cancelled = true
        if not req.started then finish(false, { method = "cancelled", error = "cancelled" }) end
    end

    local screen = opts.screen or screenForSpace(spaceId)
    local displayId = screen and screen:id()
    local spaces, index
    if screen then
        local ok, list = pcall(hs.spaces.spacesForScreen, screen)
        if ok and type(list) == "table" then
            spaces = list
            for i, sid in ipairs(list) do
                if sid == spaceId then index = i end
            end
        end
    end

    local function active()
        local ok, sid = pcall(hs.spaces.activeSpaceOnScreen, screen)
        return ok and sid or nil
    end

    -- Arrived: let Mission Control finish closing, so the next switch never toggles it
    -- mid-animation, then report.
    local function arrived(method, detail)
        poll(isClosed, CLOSE_TIMEOUT, function()
            finish(true, { method = method, detail = detail })
        end)
    end

    -- Hammerspoon's own (blocking) switch, then wait for the Space to change.
    local function classic(reason)
        local ok, res, err = pcall(hs.spaces.gotoSpace, spaceId)
        if not (ok and res) then
            return finish(false, { method = "classic", detail = reason,
                error = "hs.spaces.gotoSpace: " .. tostring(ok and err or res) })
        end
        poll(function() return active() == spaceId end, ARRIVE_TIMEOUT, function(ok2)
            if ok2 then return arrived("classic", reason) end
            finish(false, { method = "classic", detail = reason, error = "the screen never showed the Space" })
        end)
    end

    -- Close a Mission Control whose UI is up, wait for it to go, then run fn.
    local function closeThen(fn)
        if #displayGroups() > 0 then pcall(hs.spaces.toggleMissionControl) end
        poll(isClosed, CLOSE_TIMEOUT, function() fn() end)
    end

    local function viaMissionControl()
        local openedAt = now()
        if not pcall(hs.spaces.toggleMissionControl) then
            return classic("could not open Mission Control")
        end
        local buttons
        poll(function()
            buttons = spaceButtons(displayId, #spaces)
            return buttons ~= nil
        end, BAR_TIMEOUT, function(ready)
            if not ready then
                return closeThen(function() classic("Spaces bar not found") end)
            end
            local readyMs = (now() - openedAt) * 1000
            after(math.max(0, settle - (now() - openedAt)), function()
                local detail = string.format("bar at %.0f ms, click at %.0f ms", readyMs, (now() - openedAt) * 1000)
                local button = buttons[index]
                local ok, res = pcall(button.performAction, button, "AXPress")
                if not (ok and res) then
                    return closeThen(function() classic("click failed; " .. detail) end)
                end
                local function arrivedOr(cond)
                    return function() return active() == spaceId or cond() end
                end
                -- Wait for the Space to change. Mission Control's UI going away without it
                -- means the click was ignored (clicked while it was still opening).
                poll(arrivedOr(function() return #displayGroups() == 0 end), ARRIVE_TIMEOUT, function()
                    poll(arrivedOr(isClosed), CLOSE_TIMEOUT, function()
                        if active() == spaceId then return arrived("fast", detail) end
                        closeThen(function() classic("click ignored; " .. detail) end)
                    end)
                end)
            end)
        end)
    end

    local function begin()
        -- Wait for any other switch, and for a Mission Control that's open or closing.
        poll(function() return lockFree() and isClosed() end, IDLE_TIMEOUT, function(idle)
            if not lockFree() then
                return finish(false, { method = "none", error = "another Space switch is still running" })
            end
            -- Only now: a switch queued behind another must judge the Space it left.
            if active() == spaceId then
                return finish(true, { method = "already" })
            end
            local l = lock()
            l.owner, l.since = req, now()
            req.started = true
            if not idle then
                return classic("Mission Control was already open") -- gotoSpace copes with an open one
            end
            if not fast then return classic("fast switching is off") end
            if not (index and displayId and hs.axuielement and hs.spaces.toggleMissionControl) then
                return classic("fast switching unavailable")
            end
            viaMissionControl()
        end)
    end

    -- Always asynchronous: the callback never runs before switchTo() returns.
    after(0, begin)
    return handle
end

return M
