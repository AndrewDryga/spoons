--- === ShowKeyPresses ===
---
--- Keystroke visualizer for Hammerspoon. Shows keys, shortcuts, and special keys as overlay pills.
--- The event tap only observes: every callback returns false, so keystrokes always pass through.
---
--- Download: https://github.com/AndrewDryga/spoons/raw/main/ShowKeyPresses.spoon.zip
---
-- ShowKeyPresses.spoon — a tiny keystroke visualizer (ALL keys or shortcuts-only)
local obj          = {}
obj.__index        = obj

---@diagnostic disable-next-line: undefined-global, lowercase-global
hs                 = hs or {}

-- Logger (kept for consistency with other Spoons; informational only)
obj.logger         = hs.logger and hs.logger.new and hs.logger.new('ShowKeyPresses') or nil

-- Spoon metadata (keep aligned with folder name)
obj.name           = "ShowKeyPresses"
obj.version        = "1.2.0"
obj.author         = "Andrew Dryga"
obj.homepage       = "https://github.com/AndrewDryga/spoons"
obj.license        = "MIT - https://opensource.org/licenses/MIT"

-- ====== CONFIG (defaults) ======
obj.cfg            = {
    -- what to show
    showText                  = true,  -- true = show all keys (typed characters). false = only shortcuts (mod+key) and specials
    showModifiersAlone        = false, -- show ⇧/⌘ press by itself
    suppressAutoRepeat        = true,  -- hide held-key repeats

    -- repeat visualization
    showRepeatCount           = true, -- show ×N when the same key is pressed repeatedly
    repeatCountWindow         = 1.0,  -- seconds to aggregate same-key presses
    repeatCountPrefix         = "×",

    -- look & placement
    position                  = "bottomcenter", -- "center" | "bottomcenter" | "topcenter"
    screenMargin              = { x = 0, y = 84 },
    maxPills                  = 3,
    fontName                  = "Menlo",
    uiFontName                = ".AppleSystemUIFont",
    fontSize                  = 22,
    modifierFontScale         = 1.0,
    specialFontScale          = 1.0,
    textColor                 = { white = 1 },
    pillBg                    = { white = 0, alpha = 0.68 },
    cornerRadius              = 12,
    pillPadX                  = 12,
    pillPadY                  = 8,
    spacing                   = 8,
    streamTTL                 = 2, -- seconds the strip stays visible since last key
    level                     = hs.canvas.windowLevels.overlay,
    fadeOutDuration           = 0.1,
    -- placement and styling enhancements
    bottomPct                 = 0.2, -- place strip at 20% from bottom of the screen
    pillStroke                = { white = 1, alpha = 0.18 },
    pillStrokeWidth           = 1,
    pillStrokeFn              = { red = 0.3, green = 0.5, blue = 1.0, alpha = 0.35 },
    textShadowOffset          = { x = 0, y = 1 },
    textShadowColor           = { white = 0, alpha = 0.3 },
    textVerticalBiasDefault   = 8,
    textVerticalBiasPunct     = 8,
    textVerticalBiasFn        = 8,
    textVerticalBiasFnWide    = 8,
    textVerticalBiasModifier  = 8,
    textVerticalBiasBackspace = 8,
    textVerticalBiasSpace     = 8,
    spaceLabel                = "Space",
    spaceMinWidth             = 72,
    spaceFontScale            = 1.0,

    -- toggling
    toggleAlert               = true, -- flash "Key overlay on/off" when toggled

    -- safety
    blacklistedApps           = { "1Password", "Bitwarden", "Keychain Access" },
}

-- ====== INTERNAL STATE ======
obj._tap           = nil
obj._canvas        = nil
obj._pills         = {} -- { {label=..., ts=..., isFn=..., count=...}, ... }
obj._hideTmr       = nil
obj._fadeTmr       = nil
obj._lastPushed    = nil
obj._downMap       = {}

-- ====== SYMBOLS / MAPS ======
local specials     = {
    ["return"] = "⏎",
    enter = "⌤",
    tab = "⇥",
    space = "␣",
    delete = "⌫",
    forwarddelete = "⌦",
    escape = "ESC",
    up = "↑",
    down = "↓",
    left = "←",
    right = "→",
    home = "↖",
    ["end"] = "↘",
    pageup = "⇞",
    pagedown = "⇟",
    f1 = "F1",
    f2 = "F2",
    f3 = "F3",
    f4 = "F4",
    f5 = "F5",
    f6 = "F6",
    f7 = "F7",
    f8 = "F8",
    f9 = "F9",
    f10 = "F10",
    f11 = "F11",
    f12 = "F12",
    f13 = "F13",
    f14 = "F14",
    f15 = "F15",
    f16 = "F16",
    f17 = "F17",
    f18 = "F18",
    f19 = "F19",
    f20 = "F20",
    f21 = "F21",
    f22 = "F22",
    f23 = "F23",
    f24 = "F24",
    grave = "`",
    ["`"] = "`",
    minus = "−",
    equal = "=",
    leftbracket = "[",
    rightbracket = "]",
    backslash = "\\",
    semicolon = ";",
    quote = "’",
    comma = ",",
    period = ".",
    slash = "/",
}

local modGlyph     = { cmd = "⌘", alt = "⌥", ctrl = "⌃", shift = "⇧", fn = "fn" }

-- ====== HELPERS ======
local function frontAppBlacklisted(blacklist)
    local app = hs.application.frontmostApplication()
    if not app then return false end
    local name = app:name() or ""
    for _, bad in ipairs(blacklist or {}) do
        if name:find(bad, 1, true) then return true end
    end
    return false
end

-- translate keycode -> human label
local keyNameByCode = {}
for name, code in pairs(hs.keycodes.map) do
    keyNameByCode[code] = name
end

local function currentFlagsOfEvent(ev)
    local f = ev:getFlags()
    return { cmd = f.cmd, alt = f.alt, ctrl = f.ctrl, shift = f.shift, fn = f.fn }
end

-- Build a human-friendly "modifier alone" label (⇧, ⌘, etc.)
local function labelForModifiers(flags)
    local out = ""
    for _, m in ipairs({ "ctrl", "alt", "shift", "cmd", "fn" }) do
        if flags[m] then out = out .. modGlyph[m] .. " " end
    end
    local trimmed = out:gsub("%s+$", "")
    -- Ignore bare 'fn' (programmable keyboards often toggle this alone)
    if trimmed == modGlyph.fn or trimmed == "fn" then return nil end
    return (#trimmed > 0) and trimmed or nil
end

local function keyLabel(code, flags, cfg)
    local name = keyNameByCode[code] or ("key" .. tostring(code))
    local base

    -- map special names to glyphs or characters
    if specials[name] then
        base = specials[name]
    elseif name:match("^pad%d$") then
        base = name:sub(4, 4) -- keypad digits -> "0".."9"
    elseif name == "space" then
        base = "␣"
    elseif #name == 1 then
        base = name:upper()
    else
        base = name
    end

    -- Normalize fn+digit to F-keys, and avoid prefixing 'fn' glyph in that case
    local ignoreFnInMods = false
    if flags.fn then
        local d = nil
        if name:match("^%d+$") then
            d = tonumber(name)
        elseif name:match("^pad%d$") then
            d = tonumber(name:sub(4, 4))
        end
        if d then
            base = "F" .. tostring(d)
            ignoreFnInMods = true
        end
    end

    -- Should we show plain characters?
    local anyMod = flags.cmd or flags.alt or flags.ctrl or flags.shift or flags.fn
    if not cfg.showText and not anyMod and not specials[name] then
        -- shortcuts-only mode: show only specials (handled above) or modifier-alone (handled elsewhere)
        return nil
    end

    -- prepend modifiers if present
    local out = ""
    for _, m in ipairs({ "ctrl", "alt", "shift", "cmd", "fn" }) do
        -- skip 'fn' when normalized to F-keys OR for any F-key base
        local skipFn = m == "fn" and (ignoreFnInMods or (type(base) == "string" and base:match("^F%d+$")))
        if flags[m] and not skipFn then
            out = out .. modGlyph[m] .. " "
        end
    end
    out = out .. base
    return out
end

-- ====== TEXT STYLE + MEASUREMENT ======
local function hasModifierGlyph(s)
    return (s:find("⌘", 1, true) or s:find("⌥", 1, true) or s:find("⌃", 1, true) or s:find("⇧", 1, true)) ~= nil
end

-- Display text, font and size for a pill label. "␣" renders as the space label;
-- backspace, modifier combos and the space label use the UI font for their glyphs.
local function textStyle(label, cfg)
    local display = label
    if display:find("␣", 1, true) then
        display = (display:gsub("␣", cfg.spaceLabel or "Space"))
    end
    local baseSize = cfg.fontSize or 22
    local uiFont = cfg.uiFontName or cfg.fontName
    if display == "⌫" or display == "⌦" then
        return display, uiFont, math.floor(baseSize * (cfg.specialFontScale or 1.0))
    elseif hasModifierGlyph(display) then
        return display, uiFont, math.floor(baseSize * (cfg.modifierFontScale or 1.0))
    elseif display:find(cfg.spaceLabel or "Space", 1, true) then
        return display, uiFont, math.floor(baseSize * (cfg.spaceFontScale or 1.0)), true
    end
    return display, cfg.fontName, cfg.fontSize
end

-- getTextDrawingSize is a Cocoa layout pass; every keystroke re-lays out all
-- visible pills, so cache by font+size+text (bounded: reset when it grows large).
local MEASURE_CACHE_LIMIT = 256
local measureCache, measureCount = {}, 0
local function measureText(text, fontName, fontSize)
    local key = (fontName or "") .. "\31" .. tostring(fontSize) .. "\31" .. text
    local cached = measureCache[key]
    if cached then return cached end
    if measureCount >= MEASURE_CACHE_LIMIT then measureCache, measureCount = {}, 0 end
    local size = hs.drawing.getTextDrawingSize(text, { font = fontName, size = fontSize })
    cached = { w = size.w, h = size.h }
    measureCache[key] = cached
    measureCount = measureCount + 1
    return cached
end

-- Layout for one pill: text style, measured sizes, optional "×N" suffix, and
-- the pill's own width/height (text plus padding).
local function pillLayout(p, cfg)
    local display, fontName, fontSize, isSpace = textStyle(p.label, cfg)
    local base = measureText(display, fontName, fontSize)
    local suffix, suffixSize = nil, nil
    if cfg.showRepeatCount and p.count and p.count > 1 then
        suffix = " " .. (cfg.repeatCountPrefix or "×") .. tostring(p.count)
        suffixSize = measureText(suffix, fontName, fontSize)
    end
    local textW = base.w + (suffixSize and suffixSize.w or 0)
    local w = math.ceil(textW) + cfg.pillPadX * 2
    if isSpace then w = math.max(w, cfg.spaceMinWidth or 0) end
    return {
        display = display, fontName = fontName, fontSize = fontSize,
        base = base, suffix = suffix, suffixSize = suffixSize, textW = textW,
        w = w, h = math.ceil(base.h) + cfg.pillPadY * 2,
    }
end

-- Vertical text nudge for a label, by kind of key.
local function textBias(label, cfg)
    local fnnum = label:match("F(%d%d?%d?)") -- F1..F24, even if prefixed by "fn "
    if fnnum then
        if #fnnum >= 2 then
            return cfg.textVerticalBiasFnWide or cfg.textVerticalBiasFn or cfg.textVerticalBiasDefault or 2
        end
        return cfg.textVerticalBiasFn or cfg.textVerticalBiasDefault or 2
    elseif label == "⌫" or label == "⌦" then
        return cfg.textVerticalBiasBackspace or cfg.textVerticalBiasDefault or 8
    elseif label == "␣" then
        return cfg.textVerticalBiasSpace or cfg.textVerticalBiasDefault or 8
    elseif hasModifierGlyph(label) then
        return cfg.textVerticalBiasModifier or cfg.textVerticalBiasDefault or 8
    elseif label:match("^%p$") then
        return cfg.textVerticalBiasPunct or 0
    end
    return cfg.textVerticalBiasDefault or 2
end

local function textElement(text, layout, color, alignment, frame)
    return {
        type = "text", text = text, textFont = layout.fontName, textSize = layout.fontSize,
        textColor = color, textAlignment = alignment, frame = frame,
    }
end

local function rebuildCanvas(self)
    local cfg = self.cfg
    local front = hs.window.frontmostWindow()
    local scr = (front and front:screen()) or hs.screen.mainScreen()
    local f = scr:frame()

    -- measure (trimming to cfg.maxPills happens at push time)
    local layouts, totalW, maxH = {}, 0, 0
    for i, p in ipairs(self._pills) do
        local layout = pillLayout(p, cfg)
        layouts[i] = layout
        totalW = totalW + layout.w
        if layout.h > maxH then maxH = layout.h end
    end
    if #self._pills > 1 then totalW = totalW + cfg.spacing * (#self._pills - 1) end

    if totalW == 0 then
        if self._canvas then self._canvas:hide() end
        return
    end

    -- canvas frame
    local cx, cy
    cx = f.x + (f.w - totalW) / 2
    if cfg.bottomPct then
        -- place at a fixed percentage from the bottom
        cy = f.y + f.h - maxH - (f.h * cfg.bottomPct)
    elseif cfg.position == "center" then
        cy = f.y + (f.h - maxH) / 2
    elseif cfg.position == "topcenter" then
        cy = f.y + cfg.screenMargin.y
    else -- bottomcenter
        cy = f.y + f.h - maxH - cfg.screenMargin.y
    end

    if not self._canvas then
        self._canvas = hs.canvas.new({ x = cx, y = cy, w = totalW, h = maxH })
        self._canvas:level(cfg.level)
        -- Behavior: use labels when available, otherwise fall back to numeric flags
        pcall(function()
            if self._canvas.behaviorByLabels then
                self._canvas:behaviorByLabels({ "canJoinAllSpaces", "stationary" })
            elseif self._canvas.behavior and hs.canvas.windowBehaviors then
                local wb = hs.canvas.windowBehaviors
                self._canvas:behavior(wb.canJoinAllSpaces + wb.stationary)
            end
        end)
        if self._canvas.clickPassthrough then self._canvas:clickPassthrough(true) end
    else
        -- Reuse canvas and only update frame/contents
        self._canvas:frame({ x = cx, y = cy, w = totalW, h = maxH })
    end

    local shadowDx, shadowDy = cfg.textShadowOffset.x or 0, cfg.textShadowOffset.y or 0
    local x = 0
    local defs = {}
    for i, p in ipairs(self._pills) do
        local layout = layouts[i]
        local y0 = math.floor((maxH - layout.h) / 2)
        local yText = y0 + textBias(p.label, cfg)

        -- pill background with subtle stroke; accent stroke for function keys
        defs[#defs + 1] = {
            type = "rectangle",
            action = "fill",
            frame = { x = x, y = y0, w = layout.w, h = layout.h },
            roundedRectRadii = { xRadius = cfg.cornerRadius, yRadius = cfg.cornerRadius },
            fillColor = cfg.pillBg,
            strokeColor = (p.isFn and cfg.pillStrokeFn) or cfg.pillStroke,
            strokeWidth = cfg.pillStrokeWidth,
        }

        if layout.suffix then
            -- Repeat counter: draw base and "×N" side by side so the suffix can be tinted.
            local leftX = x + math.floor((layout.w - layout.textW) / 2)
            local baseW, suffixW = layout.base.w, layout.suffixSize.w
            local suffixX = leftX + baseW
            defs[#defs + 1] = textElement(layout.display, layout, cfg.textShadowColor, "left",
                { x = leftX + shadowDx, y = yText + shadowDy, w = baseW, h = layout.h })
            defs[#defs + 1] = textElement(layout.display, layout, cfg.textColor, "left",
                { x = leftX, y = yText, w = baseW, h = layout.h })
            defs[#defs + 1] = textElement(layout.suffix, layout, cfg.textShadowColor, "left",
                { x = suffixX + shadowDx, y = yText + shadowDy, w = suffixW, h = layout.h })
            defs[#defs + 1] = textElement(layout.suffix, layout,
                cfg.repeatCountColor or { white = 0.75, alpha = 1 }, "left",
                { x = suffixX, y = yText, w = suffixW, h = layout.h })
        else
            defs[#defs + 1] = textElement(layout.display, layout, cfg.textShadowColor, "center",
                { x = x + shadowDx, y = yText + shadowDy, w = layout.w, h = layout.h })
            defs[#defs + 1] = textElement(layout.display, layout, cfg.textColor, "center",
                { x = x, y = yText, w = layout.w, h = layout.h })
        end
        x = x + layout.w + cfg.spacing
    end

    -- Replace with a proper element array in one call
    self._canvas:replaceElements(defs)
    self._canvas:show()
end

local function stopTimers(self)
    if self._hideTmr then
        self._hideTmr:stop(); self._hideTmr = nil
    end
    if self._fadeTmr then
        self._fadeTmr:stop(); self._fadeTmr = nil
    end
end

local function queueHide(self)
    stopTimers(self)
    self._hideTmr = hs.timer.doAfter(self.cfg.streamTTL, function()
        self._hideTmr = nil
        local dur = self.cfg.fadeOutDuration or 0
        -- If no fade requested or canvas missing, just hide immediately
        if dur <= 0 or not self._canvas then
            self._pills = {}
            self._lastPushed = nil
            if self._canvas then self._canvas:hide() end
            return
        end

        -- Fade out over duration
        local steps = math.max(10, math.floor(dur / 0.03)) -- ~33ms per step (~30fps)
        local step = 0
        local interval = dur / steps
        self._fadeTmr = hs.timer.doEvery(interval, function()
            step = step + 1
            local a = math.max(0, 1 - (step / steps))
            if self._canvas and self._canvas.alpha then self._canvas:alpha(a) end
            if step >= steps then
                if self._fadeTmr then
                    self._fadeTmr:stop(); self._fadeTmr = nil
                end
                -- clear pills after TTL so stale keys don't reappear
                self._pills = {}
                self._lastPushed = nil
                if self._canvas then self._canvas:hide() end
            end
        end)
    end)
end

local function pushPill(self, label)
    local now = hs.timer.secondsSinceEpoch()
    -- cancel ongoing fade if any and reset alpha
    if self._fadeTmr then
        self._fadeTmr:stop(); self._fadeTmr = nil
    end
    if self._canvas and self._canvas.alpha then self._canvas:alpha(1.0) end
    -- De-dupe very close duplicates (e.g., when both normal and listen-only taps fire)
    if self._lastPushed and self._lastPushed.label == label and (now - self._lastPushed.when) < 0.05 then
        return
    end
    -- If repeating the same key, increment counter on the last pill
    if self.cfg.showRepeatCount then
        local last = self._pills[#self._pills]
        if last and last.label == label and (now - (last.ts or 0)) <= (self.cfg.repeatCountWindow or 1.0) then
            last.count = (last.count or 1) + 1
            last.ts = now
            self._lastPushed = { label = label, when = now }
            rebuildCanvas(self)
            queueHide(self)
            return
        end
    end
    local isFn = (type(label) == "string") and (label:match("F%d%d?%d?") ~= nil)
    -- Enforce maxPills==1 as “latest only” by resetting list
    local maxP = self.cfg.maxPills or 8
    if maxP <= 1 then
        self._pills = {}
    end
    table.insert(self._pills, { label = label, ts = now, isFn = isFn, count = 1 })
    -- Enforce maxPills immediately for >1
    while #self._pills > maxP do table.remove(self._pills, 1) end
    self._lastPushed = { label = label, when = now }
    rebuildCanvas(self)
    queueHide(self)
end

-- ====== EVENT TAP ======
local function handleEvent(self, ev)
    if frontAppBlacklisted(self.cfg.blacklistedApps) then return false end
    local t = ev:getType()
    local types = hs.eventtap.event.types

    -- modifier changes: optionally show modifiers-alone
    if t == types.flagsChanged then
        if self.cfg.showModifiersAlone then
            local flags = currentFlagsOfEvent(ev)
            local lbl = labelForModifiers(flags)
            if lbl and lbl ~= "" then
                pushPill(self, lbl)
            end
        end
        -- moved keyUp handling below (outside flagsChanged)

        return false
    end

    if t == types.keyUp then
        local code = ev:getKeyCode()
        local hadDown = self._downMap[code]
        self._downMap[code] = nil
        if not hadDown then
            local flags = currentFlagsOfEvent(ev)
            local lbl   = keyLabel(code, flags, self.cfg)
            if lbl then pushPill(self, lbl) end
        end
        return false
    end

    if t == types.keyDown then
        local code = ev:getKeyCode()
        -- mark key as down for dedup across keyUp fallback
        self._downMap[code] = true
        -- Hide held-key repeats. The autorepeat flag alone is authoritative; the old
        -- extra "same key within 0.2s of the last shown press" condition let a held
        -- key leak through as a new ×N bump every 0.2s.
        if self.cfg.suppressAutoRepeat
            and ev:getProperty(hs.eventtap.event.properties.keyboardEventAutorepeat) == 1 then
            return false
        end

        local flags = currentFlagsOfEvent(ev)
        local lbl   = keyLabel(code, flags, self.cfg)
        if lbl then pushPill(self, lbl) end
        return false
    end

    return false
end

-- ====== PUBLIC API ======
--- Initialize the Spoon
-- Returns:
--  self - the ShowKeyPresses spoon instance
function obj:init()
    return self
end

--- Merge configuration overrides into obj.cfg without starting.
-- Parameters:
--  cfg - table with configuration overrides
-- Returns:
--  self
function obj:configure(cfg)
    if cfg then for k, v in pairs(cfg) do self.cfg[k] = v end end
    return self
end

--- Start the ShowKeyPresses spoon
-- Parameters:
--  cfg - table|nil with configuration overrides (merged into obj.cfg)
function obj:start(cfg)
    self:configure(cfg)

    if not hs.accessibilityState() then
        hs.alert.show("Enable Accessibility for Hammerspoon to show keys")
    end

    if self._tap then
        self._tap:stop(); self._tap = nil
    end

    local types = { hs.eventtap.event.types.keyDown, hs.eventtap.event.types.keyUp, hs.eventtap.event.types.flagsChanged }
    -- Observe only: the handler always returns false so keys pass through. (If
    -- macOS disables the tap after a slow callback, Hammerspoon re-enables it.)
    self._tap = hs.eventtap.new(types, function(ev) return handleEvent(self, ev) end)
    self._tap:start()

    return self
end

--- Stop the ShowKeyPresses spoon and clean up resources
function obj:stop()
    if self._tap then
        self._tap:stop(); self._tap = nil
    end
    stopTimers(self) -- pending hide/fade timers would otherwise fire after stop
    if self._canvas then
        self._canvas:delete(); self._canvas = nil
    end
    self._pills = {}
    self._lastPushed = nil
    self._downMap = {}
    return self
end

--- Whether the overlay is currently running.
function obj:isRunning()
    return self._tap ~= nil
end

--- Turn the overlay on if it's off, off if it's on (with a brief alert unless
-- cfg.toggleAlert is false).
-- Returns:
--  self
function obj:toggle()
    if self._tap then self:stop() else self:start() end
    if self.cfg.toggleAlert then
        if self._toggleAlert then hs.alert.closeSpecific(self._toggleAlert) end
        self._toggleAlert = hs.alert.show(self._tap and "Key overlay on" or "Key overlay off", 0.8)
    end
    return self
end

--- Bind hotkeys for ShowKeyPresses. Calling it again replaces earlier bindings.
-- Parameters:
--  mapping - table with keys like:
--    toggle = { modsTable, keyString }
function obj:bindHotkeys(mapping)
    for _, hotkey in ipairs(self._hotkeys or {}) do hotkey:delete() end
    self._hotkeys = {}
    if mapping and mapping.toggle then
        local mods, key = mapping.toggle[1], mapping.toggle[2]
        self._hotkeys[1] = hs.hotkey.bind(mods, key, function() self:toggle() end)
    end
    return self
end

-- Public API: show a custom label immediately
--- Show a custom label immediately
-- Parameters:
--  label - string label to display as a pill
function obj:showLabel(label)
    if not label or label == "" then return self end
    pushPill(self, tostring(label))
    return self
end

return obj
