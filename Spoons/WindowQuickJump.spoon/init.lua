--- === WindowQuickJump ===
---
--- Window Quick Jump — keyboard labels on every window to jump focus without the mouse
---
--- Download: [https://github.com/AndrewDryga/spoons/raw/main/WindowQuickJump.spoon.zip](https://github.com/AndrewDryga/spoons/raw/main/WindowQuickJump.spoon.zip)

local obj = {}
obj.__index = obj

-- Metadata
obj.name = "WindowQuickJump"
obj.version = "2.0.0"
obj.author = "Andrew Dryga"
obj.homepage = "https://github.com/AndrewDryga/spoons"
obj.license = "MIT - https://opensource.org/licenses/MIT"

---@diagnostic disable-next-line: undefined-global, lowercase-global
hs = hs or {}

-- Logger
obj.logger = hs.logger.new('WindowQuickJump')

-- Window enumeration shared with WindowCycle (vendored copy of shared/windows.lua).
local Windows = dofile(debug.getinfo(1, "S").source:match("^@(.*/)") .. "windows.lua")

-- Constants
local ESCAPE_KEYCODE = 53
local BACKSPACE_KEYCODE = 51
local RETRY_DELAY = 0.12       -- s, retry once when no windows are found yet (still loading)
local DISMISS_TIMEOUT = 5      -- s, auto-dismiss the overlay so it can never get stuck
local DIMMED_ALPHA = 0.3       -- badges that no longer match the typed prefix

-- Badge geometry (points). Anatomy: a dark pill holding a lime "keycap" with the
-- label, then the window title; a hairline accent ring and a soft shadow.
--
--   +--------------------------------------------+
--   | +------+                                   |   pill height = badgeSize (30)
--   | |  A   |  Slack: general                   |   keycap = square, inset 3 on all sides
--   | +------+                                   |
--   +--------------------------------------------+
--     3      8                                 10
--
-- Corners are concentric: keycap radius = pill radius - inset, so the gap between
-- the key and the pill edge is even all the way around the curve.
local PILL_RADIUS = 9
local KEYCAP_INSET = 3         -- keycap to pill edge, all sides
local KEYCAP_TEXT_PADDING = 7  -- horizontal room around multi-letter labels
local TITLE_GAP = 8            -- keycap to title
local TITLE_PADDING = 10       -- title to the pill's right edge (= the title's vertical breathing room)
local MIN_TITLE_WIDTH = 40
local SHADOW_BLUR = 6
local SHADOW_OFFSET = 1.5      -- down
local SCREEN_EDGE = 4          -- badges stay this far inside the screen's usable area

-- Default configuration. Users override these via the public `obj.<name>` fields
-- (see the bottom of this file); they are read into `config` at :start().
local DEFAULTS = {
    maxWindows = 35,         -- maximum number of windows to label
    hintChars = "asdfghjkl", -- label keys, best first (home row)
    allScreens = true,       -- label windows on every display, not just the focused one
    badge = {
        size = 30,         -- pill height
        fontSize = 15,     -- label and title share it, so their baselines line up
        titleMaxW = 440,
        textYOffset = 0,   -- optional nudge (points); text is centered from real font metrics
        padding = 6,       -- badge offset from the window's top-left corner
        borderWidth = 1,   -- accent ring; whole points land on whole pixels (0 = none)
    },
    keys = {
        mod = {},
        num = "f20",
    },
}

-- Resolved configuration snapshot, taken from the public fields at :start().
local config = nil

-- Runtime state
local state = {
    hotkey = nil,
    tap = nil,
    numActive = false,
    targets = {},         -- { label, window, canvas, parts, dimmed }
    overlays = {},        -- screen id -> one canvas covering that display
    drawnFrames = {},     -- badge frames drawn so far (to avoid overlaps)
    typed = "",           -- label prefix typed so far
    allowRetry = true,    -- allow one retry when the window list isn't ready yet
    retryTimer = nil,     -- pending retry timer (tracked so :stop() can cancel it)
    dismissTimer = nil,   -- safety auto-dismiss timer (tracked for cancellation)
    configured = false,
}

--------------------------------------------------------------------------------
-- Helpers
--------------------------------------------------------------------------------

-- Diagnostics go through obj.logger so its level controls visibility. Enable with
-- `spoon.WindowQuickJump.debug = true` or `spoon.WindowQuickJump.logger.level = "debug"`.
local function log(...)
    local logger = obj.logger
    if logger and logger.d then
        logger.d(...)
    end
end

local function num(value, default)
    return type(value) == "number" and value or default
end

-- Normalize a modifiers list, dropping empty-string entries so callers can pass
-- `{}` or `{ "" }` interchangeably to mean "no modifier".
local function normalizeMods(mods)
    if type(mods) ~= "table" then return {} end
    local out = {}
    for _, m in ipairs(mods) do
        if type(m) == "string" and m ~= "" then
            out[#out + 1] = m
        end
    end
    return out
end

local function safeDelete(object)
    if object and type(object.delete) == "function" then
        pcall(object.delete, object)
    end
end

local function safeStop(object)
    if object and type(object.stop) == "function" then
        pcall(object.stop, object)
    end
end

local function cancelTimer(timer)
    if timer then pcall(function() timer:stop() end) end
    return nil
end

-- hs.hotkey accepts several spellings per modifier; normalize to event-flag names.
local MOD_ALIASES = {
    cmd = "cmd", command = "cmd", ["⌘"] = "cmd",
    alt = "alt", option = "alt", opt = "alt", ["⌥"] = "alt",
    ctrl = "ctrl", control = "ctrl", ["⌃"] = "ctrl",
    shift = "shift", ["⇧"] = "shift",
}

-- Whether a key event is the toggle hotkey itself (same key AND same modifiers,
-- so e.g. a ⌘⌥J toggle never swallows the plain "J" label key).
local function isToggleKey(event)
    local keys = config and config.keys
    if not (keys and keys.code) or event:getKeyCode() ~= keys.code then return false end
    local flags = event:getFlags() or {}
    for _, mod in ipairs({ "cmd", "alt", "ctrl", "shift" }) do
        if (flags[mod] and true or false) ~= (keys.modSet[mod] == true) then return false end
    end
    return true
end

--------------------------------------------------------------------------------
-- Labels
--------------------------------------------------------------------------------

-- Split a hint-key string into its characters (lowercased, UTF-8 aware, deduped).
local function hintAlphabet(chars)
    local out, seen = {}, {}
    if type(chars) == "string" and utf8.len(chars) then
        for _, code in utf8.codes(chars:lower()) do
            local ch = utf8.char(code)
            if not seen[ch] and not ch:match("%s") then
                seen[ch] = true
                out[#out + 1] = ch
            end
        end
    end
    return out
end

-- Prefix-free labels (no label is the start of another), shortest first, so
-- typing a label is never ambiguous and needs no timeout. Starts with one label
-- per key; while that's not enough, the LAST of the shortest labels becomes a
-- prefix for a new row of two-letter labels. So the first windows keep the
-- best single keys. Returns at least `count` labels; callers use the first `count`.
local function hintLabels(count, alphabet)
    local labels = {}
    for i, ch in ipairs(alphabet) do labels[i] = ch end
    while #labels < count do
        local shortest = #labels[1]
        local last = 1
        for i, label in ipairs(labels) do
            if #label == shortest then last = i end
        end
        local prefix = table.remove(labels, last)
        for _, ch in ipairs(alphabet) do labels[#labels + 1] = prefix .. ch end
    end
    return labels
end

--------------------------------------------------------------------------------
-- Text measurement (cached per pass)
--------------------------------------------------------------------------------

-- Cache keyed by font+size+text. Cleared at the start of each pass so it stays
-- bounded, while still de-duplicating the repeated getTextDrawingSize calls a
-- single overlay pass makes (e.g. ellipsize search + the final measure).
local measureCache = {}

local function measureText(text, fontSize, font)
    local fontName = font or ".AppleSystemUIFont"
    local key = fontName .. "\0" .. tostring(fontSize) .. "\0" .. (text or "")
    local cached = measureCache[key]
    if cached then return cached end

    local size = hs.drawing.getTextDrawingSize(text, { font = fontName, size = fontSize })
    local result = { w = math.ceil(size.w), h = math.ceil(size.h) }
    measureCache[key] = result
    return result
end

local function ellipsizeText(text, maxWidth, fontSize)
    if not text or text == "" then
        return ""
    end

    if measureText(text, fontSize).w <= maxWidth then
        return text
    end

    -- Cut on character boundaries: slicing bytes can split a multi-byte UTF-8
    -- character (Cyrillic, CJK, emoji, "…") and render garbage. Fall back to
    -- bytes only if the title isn't valid UTF-8 to begin with.
    local charCount = utf8.len(text)
    local function prefix(n)
        if not charCount then return text:sub(1, n) end
        local nextChar = utf8.offset(text, n + 1)
        return text:sub(1, (nextChar or (#text + 1)) - 1)
    end

    local ellipsis = "…"
    local low, high = 1, charCount or #text
    local bestFit = ""

    while low <= high do
        local mid = (low + high) // 2
        local candidate = prefix(mid) .. ellipsis
        if measureText(candidate, fontSize).w <= maxWidth then
            bestFit = candidate
            low = mid + 1
        else
            high = mid - 1
        end
    end

    return bestFit ~= "" and bestFit or ellipsis
end

--------------------------------------------------------------------------------
-- Badge rendering
--------------------------------------------------------------------------------

-- One look in light and dark mode: the badge is a dark HUD over arbitrary window
-- content (a light-mode Mac often sits under dark apps), so a single high-contrast
-- style reads everywhere. The focused window's badge is blue with a white key.
local STYLE = {
    normal = {
        pill   = { red = 0.110, green = 0.110, blue = 0.118, alpha = 0.94 }, -- #1C1C1E
        -- Lime: the eye's peak sensitivity (hi-vis), and the hue furthest from the
        -- usual desktop accents (blue focus, purple, orange/red, terminal green).
        keyTop = { red = 0.886, green = 1.000, blue = 0.420, alpha = 1.0 },  -- #E2FF6B
        keyBot = { red = 0.776, green = 0.941, blue = 0.235, alpha = 1.0 },  -- #C6F03C
        label  = { red = 0.110, green = 0.110, blue = 0.118, alpha = 1.0 },
        title  = { red = 0.961, green = 0.961, blue = 0.969, alpha = 1.0 },  -- #F5F5F7
        ring   = { red = 0.776, green = 0.941, blue = 0.235, alpha = 0.95 },
    },
    focused = {
        pill   = { red = 0.039, green = 0.518, blue = 1.000, alpha = 0.96 }, -- #0A84FF
        keyTop = { red = 1.000, green = 1.000, blue = 1.000, alpha = 1.0 },
        keyBot = { red = 0.910, green = 0.945, blue = 1.000, alpha = 1.0 },
        label  = { red = 0.000, green = 0.380, blue = 0.860, alpha = 1.0 },
        title  = { red = 1.000, green = 1.000, blue = 1.000, alpha = 1.0 },
        -- deep blue, not white, so the white key keeps an edge over light pages
        ring   = { red = 0.000, green = 0.300, blue = 0.750, alpha = 1.0 },
    },
    shadow = { red = 0, green = 0, blue = 0, alpha = 0.35 },
}

local BOLD_FONT, REGULAR_FONT = ".AppleSystemUIFontBold", ".AppleSystemUIFont"

-- Real font metrics (points) so text is centered by its glyphs, not guessed
-- offsets. Falls back to SF Pro's proportions if hs.styledtext isn't available.
local function fontMetrics(size)
    local ok, info = pcall(function() return hs.styledtext.fontInfo({ name = REGULAR_FONT, size = size }) end)
    if ok and type(info) == "table" and info.ascender and info.capHeight and info.descender then
        return { ascender = info.ascender, descender = info.descender, capHeight = info.capHeight }
    end
    return { ascender = size * 0.9668, descender = -size * 0.2109, capHeight = size * 0.7046 }
end

local function doRectsOverlap(rect1, rect2)
    return not (rect1.x > rect2.x + rect2.w or
        rect1.x + rect1.w < rect2.x or
        rect1.y > rect2.y + rect2.h or
        rect1.y + rect1.h < rect2.y)
end

local function findNonOverlappingPosition(badgeFrame, existingFrames, padding)
    local adjusted = { x = badgeFrame.x, y = badgeFrame.y, w = badgeFrame.w, h = badgeFrame.h }

    local foundOverlap = true
    while foundOverlap do
        foundOverlap = false
        for _, existingFrame in ipairs(existingFrames) do
            if doRectsOverlap(adjusted, existingFrame) then
                adjusted.y = existingFrame.y + existingFrame.h + padding
                foundOverlap = true
                break
            end
        end
    end

    return adjusted
end

-- One transparent canvas per display holds all of its badges: a single window to
-- create and show instead of one per badge (measured 3-4x less main-thread time).
-- Canvases ignore mouse events unless given a mouse callback, so clicks pass
-- through to the windows underneath.
local function overlayFor(screen)
    local id = screen:id()
    local overlay = state.overlays[id]
    if not overlay then
        local full = screen:fullFrame()
        local canvas = hs.canvas.new({ x = full.x, y = full.y, w = full.w, h = full.h })
        canvas:level(hs.canvas.windowLevels.overlay)
        overlay = { canvas = canvas, origin = { x = full.x, y = full.y }, usable = screen:frame() }
        state.overlays[id] = overlay
    end
    return overlay
end

-- Draw one badge into its display's overlay, top-left at `anchor` (kept inside the
-- screen and nudged down past badges already drawn). `scale` is the display's
-- backing scale: the text baseline snaps to its pixel grid so glyphs render crisp.
-- Returns { canvas, parts } where parts lists each element's colors for dimming.
--
-- Elements per badge (ids "badge<n>.<part>"): pill (with shadow), key, label,
-- title, ring (last, so nothing covers it).
--
-- `keyWidths` maps label length -> keycap width for this pass, so every label of
-- the same length gets an identical key ("SA" and "SS" match).
local function drawBadge(n, screen, anchor, label, title, isActive, scale, keyWidths)
    local badge = config.badge
    local style = isActive and STYLE.focused or STYLE.normal
    local metrics = config.metrics
    local fontSize = badge.fontSize
    local h = badge.size
    local keyText = label:upper()

    local keyH = h - 2 * KEYCAP_INSET
    local keyW = keyWidths[utf8.len(keyText) or #keyText] or keyH
    local titleX = KEYCAP_INSET + keyW + TITLE_GAP
    local shownTitle = ellipsizeText(title, badge.titleMaxW, fontSize)
    local titleW = math.max(MIN_TITLE_WIDTH, measureText(shownTitle, fontSize).w)
    local w = titleX + titleW + TITLE_PADDING

    -- Put the baseline where capital letters are centered on the badge's middle
    -- (which is also the keycap's middle), snapped to the pixel grid. Floor, not
    -- round: geometrically centered caps read slightly low, so lean up a hair.
    local px = 1 / (scale or 1)
    local baseline = math.floor((h / 2 + metrics.capHeight / 2) / px) * px + badge.textYOffset
    local textTop = baseline - metrics.ascender
    local lineH = math.ceil(metrics.ascender - metrics.descender) + 1

    local overlay = overlayFor(screen)
    local usable = overlay.usable
    local frame = findNonOverlappingPosition({
        x = math.max(usable.x + SCREEN_EDGE, math.min(anchor.x, usable.x + usable.w - w - SCREEN_EDGE)),
        y = math.max(usable.y + SCREEN_EDGE, anchor.y),
        w = w, h = h,
    }, state.drawnFrames, badge.padding)
    frame.y = math.min(frame.y, usable.y + usable.h - h - SCREEN_EDGE) -- never below the screen
    table.insert(state.drawnFrames, frame)

    local canvas = overlay.canvas
    local x, y = frame.x - overlay.origin.x, frame.y - overlay.origin.y -- canvas-local
    local first = canvas:elementCount() + 1
    local id = "badge" .. n .. "."
    local shadow = { blurRadius = SHADOW_BLUR, color = STYLE.shadow, offset = { h = -SHADOW_OFFSET, w = 0 } }

    canvas:appendElements({
        id = id .. "pill",
        type = "rectangle",
        action = "fill",
        fillColor = style.pill,
        roundedRectRadii = { xRadius = PILL_RADIUS, yRadius = PILL_RADIUS },
        frame = { x = x, y = y, w = w, h = h },
        withShadow = true,
        shadow = shadow,
    }, {
        id = id .. "key",
        type = "rectangle",
        action = "fill",
        fillGradient = "linear",
        fillGradientColors = { style.keyTop, style.keyBot },
        fillGradientAngle = 90,
        roundedRectRadii = { xRadius = PILL_RADIUS - KEYCAP_INSET, yRadius = PILL_RADIUS - KEYCAP_INSET },
        frame = { x = x + KEYCAP_INSET, y = y + KEYCAP_INSET, w = keyW, h = keyH },
    }, {
        id = id .. "label",
        type = "text",
        text = keyText,
        textFont = BOLD_FONT,
        textSize = fontSize,
        textColor = style.label,
        textAlignment = "center",
        frame = { x = x + KEYCAP_INSET, y = y + textTop, w = keyW, h = lineH },
    }, {
        id = id .. "title",
        type = "text",
        text = shownTitle,
        textFont = REGULAR_FONT,
        textSize = fontSize,
        textColor = style.title,
        textAlignment = "left",
        textLineBreak = "clip",
        frame = { x = x + titleX, y = y + textTop, w = titleW + 1, h = lineH },
    })
    local parts = {
        { first, "fillColor", style.pill },
        { first, "shadow", shadow },
        { first + 1, "fillGradientColors", { style.keyTop, style.keyBot } },
        { first + 2, "textColor", style.label },
        { first + 3, "textColor", style.title },
    }

    local bw = badge.borderWidth
    if bw > 0 then
        -- Centered on a path inset by half the stroke, so it fills exactly the
        -- outermost `bw` points of the pill (whole pixels for whole-point widths).
        canvas:appendElements({
            id = id .. "ring",
            type = "rectangle",
            action = "stroke",
            strokeColor = style.ring,
            strokeWidth = bw,
            roundedRectRadii = { xRadius = PILL_RADIUS - bw / 2, yRadius = PILL_RADIUS - bw / 2 },
            frame = { x = x + bw / 2, y = y + bw / 2, w = w - bw, h = h - bw },
        })
        parts[#parts + 1] = { first + 4, "strokeColor", style.ring }
    end

    return { canvas = canvas, parts = parts }
end

local function fade(color, factor)
    local out = {}
    for k, v in pairs(color) do out[k] = v end
    out.alpha = (color.alpha or 1) * factor
    return out
end

-- Fade a badge's colors (all its elements share one canvas with other badges, so
-- dimming one badge means scaling its own colors, not the canvas alpha).
local function setBadgeAlpha(target, factor)
    for _, part in ipairs(target.parts) do
        local index, attribute, value = part[1], part[2], part[3]
        if attribute == "fillGradientColors" then
            value = { fade(value[1], factor), fade(value[2], factor) }
        elseif attribute == "shadow" then
            value = { blurRadius = value.blurRadius, offset = value.offset, color = fade(value.color, factor) }
        else
            value = fade(value, factor)
        end
        pcall(function() target.canvas:elementAttribute(index, attribute, value) end)
    end
end

-- Dim the badges that no longer match what's been typed.
local function refreshDimming()
    local typed = state.typed
    for _, target in ipairs(state.targets) do
        local dim = typed ~= "" and target.label:sub(1, #typed) ~= typed
        if dim ~= (target.dimmed == true) then
            setBadgeAlpha(target, dim and DIMMED_ALPHA or 1.0)
            target.dimmed = dim
        end
    end
end

--------------------------------------------------------------------------------
-- Number mode (overlay + key capture)
--------------------------------------------------------------------------------

local function exitNumberMode()
    log("Exiting number mode")

    state.retryTimer = cancelTimer(state.retryTimer)
    state.dismissTimer = cancelTimer(state.dismissTimer)

    safeStop(state.tap)
    state.tap = nil

    for _, overlay in pairs(state.overlays) do
        safeDelete(overlay.canvas)
    end
    state.overlays = {}
    state.targets = {}
    state.drawnFrames = {}
    state.typed = ""

    state.numActive = false
end

local function activate(target)
    if Windows.isUsable(target.window) then
        pcall(function() target.window:focus() end) -- focus() also raises
    end
end

-- Key handling while the overlay is up. Returns true to consume the key.
local function handleKey(event)
    local keyCode = event:getKeyCode()

    -- Escape, or the toggle hotkey again, closes the overlay. Consume the toggle
    -- key: if it passed through, the hotkey would fire and reopen the overlay.
    if keyCode == ESCAPE_KEYCODE or isToggleKey(event) then
        exitNumberMode()
        return true
    end

    -- Shortcuts (⌘A, ⌃C, ...) close the overlay and go through to the app, so a
    -- shortcut can never be mistaken for a label.
    local flags = event:getFlags() or {}
    if flags.cmd or flags.ctrl or flags.alt then
        exitNumberMode()
        return false
    end

    if keyCode == BACKSPACE_KEYCODE then
        if state.typed ~= "" then
            local lastChar = utf8.offset(state.typed, -1)
            state.typed = lastChar and state.typed:sub(1, lastChar - 1) or ""
            refreshDimming()
        end
        return true
    end

    local chars = event:getCharacters()
    if not chars or chars == "" then
        return false -- modifier-only / non-printable: keep the overlay up
    end

    local typed = state.typed .. chars:lower()
    local partial = false
    for _, target in ipairs(state.targets) do
        if target.label == typed then
            exitNumberMode()
            activate(target)
            return true
        end
        if target.label:sub(1, #typed) == typed then partial = true end
    end

    if partial then
        state.typed = typed
        refreshDimming()
        return true
    end

    -- Not a label: close. Let the key through only if nothing was typed yet, so a
    -- half-typed label never leaks stray characters into the app.
    local passThrough = state.typed == ""
    exitNumberMode()
    return not passThrough
end

local function enterNumberMode()
    log("Entering number mode")
    measureCache = {} -- bound the cache to a single pass
    local startedAt = config.debug and hs.timer.absoluteTime()

    local screens = config.allScreens and Windows.screensFocusedFirst() or { Windows.focusedScreen() }
    local records, recScreens, scales = {}, {}, {}
    for _, group in ipairs(Windows.windowsByScreen(screens)) do
        local okScale, mode = pcall(function() return group.screen:currentMode() end)
        local scale = (okScale and type(mode) == "table" and tonumber(mode.scale)) or 1
        for _, rec in ipairs(group.windows) do
            if #records < config.maxWindows then
                records[#records + 1] = rec
                recScreens[#records] = group.screen
                scales[#records] = scale
            end
        end
    end

    if #records == 0 then
        -- Retry once in case windows are still loading after a Space switch.
        if state.allowRetry then
            state.allowRetry = false
            exitNumberMode()
            state.retryTimer = hs.timer.doAfter(RETRY_DELAY, enterNumberMode)
            return
        end
        log("No windows to label")
        exitNumberMode()
        return
    end

    state.allowRetry = true
    state.numActive = true
    state.typed = ""
    state.drawnFrames = {}
    state.overlays = {}
    state.targets = {}

    local labels = hintLabels(#records, config.hintChars)

    -- One keycap width per label length: single letters get the square key (wide
    -- glyphs like "G" must not stretch it); longer labels get the width of the
    -- widest label of that length, so equal-length keys match exactly.
    local keyH = config.badge.size - 2 * KEYCAP_INSET
    local keyWidths = { [1] = keyH }
    for i = 1, #records do
        local text = labels[i]:upper()
        local len = utf8.len(text) or #text
        if len > 1 then
            local w = math.max(keyH, measureText(text, config.badge.fontSize, BOLD_FONT).w + 2 * KEYCAP_TEXT_PADDING)
            keyWidths[len] = math.max(keyWidths[len] or 0, w)
        end
    end

    -- Draw window badges and build the label -> target map in one pass.
    local focusedWindowId = Windows.id(hs.window.focusedWindow())
    local padding = config.badge.padding
    for i, rec in ipairs(records) do
        local isActive = focusedWindowId ~= nil and rec.id == focusedWindowId
        local anchor = { x = rec.frame.x + padding, y = rec.frame.y + padding }
        local drawn = drawBadge(i, recScreens[i], anchor, labels[i], Windows.label(rec), isActive, scales[i], keyWidths)
        state.targets[#state.targets + 1] = { label = labels[i], window = rec.window,
            canvas = drawn.canvas, parts = drawn.parts }
    end

    -- One show per display, once all of its badges are in place.
    for _, overlay in pairs(state.overlays) do
        overlay.canvas:show()
    end

    if startedAt then
        log(string.format("Labeled %d window(s) in %.1f ms", #records,
            (hs.timer.absoluteTime() - startedAt) / 1e6))
    end

    -- Capture keystrokes. Keys that don't continue a label close the overlay.
    state.tap = hs.eventtap.new({ hs.eventtap.event.types.keyDown }, handleKey)

    -- Abort cleanly if the tap can't actually run (e.g. Accessibility revoked),
    -- so we never leave an overlay up with no way to dismiss it.
    local started = state.tap ~= nil and pcall(function() state.tap:start() end)
    if started and state.tap.isEnabled then
        started = state.tap:isEnabled()
    end
    if not started then
        log("Event tap failed to start; aborting number mode")
        exitNumberMode()
        return
    end

    -- Safety net: auto-dismiss after a while so the overlay can't get stuck even
    -- if the tap is silently disabled by the OS mid-session.
    state.dismissTimer = hs.timer.doAfter(DISMISS_TIMEOUT, exitNumberMode)
end

local function toggle()
    if state.numActive then
        exitNumberMode()
    else
        enterNumberMode()
    end
end

-- Bind the toggle hotkey.
local function bindHotkeys()
    state.hotkey = hs.hotkey.bind(config.keys.mod, config.keys.num, toggle)
end

--------------------------------------------------------------------------------
-- Spoon API
--------------------------------------------------------------------------------

function obj:init()
    return self
end

function obj:start()
    if state.configured then self:stop() end -- re-bind cleanly on reconfigure

    local alphabet = hintAlphabet(self.hintChars)
    if #alphabet < 2 then
        log("hintChars needs at least 2 distinct characters; using the default")
        alphabet = hintAlphabet(DEFAULTS.hintChars)
    end

    local keys = self._keys or {}
    config = {
        debug = self.debug == true,
        maxWindows = num(self.maxWindows, DEFAULTS.maxWindows),
        hintChars = alphabet,
        allScreens = self.allScreens ~= false,
        badge = {
            size = num(self.badgeSize, DEFAULTS.badge.size),
            fontSize = num(self.badgeFontSize, DEFAULTS.badge.fontSize),
            titleMaxW = num(self.titleMaxWidth, DEFAULTS.badge.titleMaxW),
            textYOffset = num(self.textYOffset, DEFAULTS.badge.textYOffset),
            padding = num(self.badgePadding, DEFAULTS.badge.padding),
            borderWidth = math.max(0, num(self.badgeBorderWidth, DEFAULTS.badge.borderWidth)),
        },
        metrics = fontMetrics(num(self.badgeFontSize, DEFAULTS.badge.fontSize)),
        keys = {
            mod = keys.mod or DEFAULTS.keys.mod,
            num = keys.num or DEFAULTS.keys.num,
        },
    }
    config.keys.code = hs.keycodes.map[config.keys.num]
    config.keys.modSet = {}
    for _, mod in ipairs(config.keys.mod) do
        local name = MOD_ALIASES[string.lower(mod)] or MOD_ALIASES[mod]
        if name then config.keys.modSet[name] = true end
    end

    -- Honor `spoon.WindowQuickJump.debug = true` (the logger.level setter works too).
    if config.debug then
        pcall(function() obj.logger.setLogLevel('debug') end)
    end

    bindHotkeys()
    state.configured = true
    log("Started")
    return self
end

function obj:stop()
    exitNumberMode() -- cancels timers, stops the tap, deletes canvases
    safeDelete(state.hotkey)
    state.hotkey = nil
    state.allowRetry = true
    state.configured = false
    log("Stopped")
    return self
end

--- WindowQuickJump:toggle()
--- Method
--- Show the window labels, or close them if they're showing. Lets you trigger the
--- overlay from anything (a URL event, another hotkey library). Requires :start().
---
--- Returns:
---  * The WindowQuickJump object
function obj:toggle()
    if not state.configured then
        log("toggle() called before start(); ignoring")
        return self
    end
    toggle()
    return self
end

function obj:bindHotkeys(mapping)
    if mapping and mapping.toggle then
        local mods, key = table.unpack(mapping.toggle)
        self._keys = { mod = normalizeMods(mods), num = key }
    end
    return self
end

-- Public configuration (set these on the spoon before calling :start())
obj.debug = false
obj.maxWindows = DEFAULTS.maxWindows
obj.hintChars = DEFAULTS.hintChars
obj.allScreens = DEFAULTS.allScreens
obj.badgeSize = DEFAULTS.badge.size
obj.badgeFontSize = DEFAULTS.badge.fontSize
obj.titleMaxWidth = DEFAULTS.badge.titleMaxW
obj.textYOffset = DEFAULTS.badge.textYOffset
obj.badgePadding = DEFAULTS.badge.padding
obj.badgeBorderWidth = DEFAULTS.badge.borderWidth

return obj
