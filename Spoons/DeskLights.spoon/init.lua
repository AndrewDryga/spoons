--- === DeskLights ===
---
--- A Razer Chroma mouse mat in sync with a Dygma Defy keyboard: the mat glows in the
--- underglow color of the keyboard's active layer and follows every layer switch. Your
--- scripts can also use the mat as a notification light: a pulse, a flash or a light
--- running around it.
---
--- The keyboard is only read, never changed: the spoon listens for the layer changes
--- the Defy announces (firmware 2.3+, the same ones Bazecor's Layer Lens uses) and reads
--- which colors the layers use. It doesn't touch the keyboard while Bazecor is running,
--- and leaves the mat alone while Razer Synapse or OpenRGB is running.
---
--- A tiny helper, built on first use (needs Xcode Command Line Tools:
--- `xcode-select --install`), talks to both devices, so the lights never wait on
--- Hammerspoon. Supported: Razer Strider Chroma and Dygma Defy.
---
--- Download: [https://github.com/AndrewDryga/spoons/raw/main/DeskLights.spoon.zip](https://github.com/AndrewDryga/spoons/raw/main/DeskLights.spoon.zip)

local obj = {}
obj.__index = obj

-- Metadata
obj.name = "DeskLights"
obj.version = "1.0.0"
obj.author = "Andrew Dryga"
obj.homepage = "https://github.com/AndrewDryga/spoons"
obj.license = "MIT - https://opensource.org/licenses/MIT"

---@diagnostic disable-next-line: undefined-global, lowercase-global
hs = hs or {}

obj.logger = hs.logger.new("DeskLights")

local SPOON_DIR = debug.getinfo(1, "S").source:match("^@(.*/)") or "./"
local HELPER_SOURCE = SPOON_DIR .. "DeskLightsHelper.swift"

-- Dygma Defy LEDs in `colormap.map`: 178 per layer, the keys first, then the underglow
-- (70-176). LED 177 is a separate status LED, so it doesn't count.
local DEFY_LEDS, UNDERGLOW_FIRST, UNDERGLOW_LAST = 178, 70, 176

-- Notification effects and their default period (seconds per cycle).
local EFFECTS = { pulse = 1.6, flash = 0.5, chase = 1.2, solid = 0 }

local DEFAULTS = {
    pollInterval = 0.03,            -- s between asking for the layer, on firmware that doesn't announce it
    fade = 0.08,                    -- s crossfade when the mat changes color (0 = instant)
    layerDelay = 0.05,              -- s to hold a layer change: the keyboard's halves repaint a bit later
    brightness = 1.0,               -- mat brightness, 0..1
    saturation = 1.0,               -- layer colors' saturation on the mat, 0..1 (lower = toward white)
    followKeyboardBrightness = true, -- also dim the mat with the keyboard's underglow brightness
    layerColors = {},               -- per-layer overrides, Bazecor numbering: { [2] = "#FF0000" }
    offWhenScreensSleep = true,     -- dark mat while the screens sleep
    keyboardApps = { "com.dygmalab.bazecor" }, -- let go of the keyboard while these run
    matApps = { "com.razer.synapse", "com.razer.chroma", "com.yourcompany.OpenRGB" }, -- leave the mat alone while these run
}

local OPTIONS = { "pollInterval", "fade", "layerDelay", "brightness", "saturation", "followKeyboardBrightness", "layerColors",
    "offWhenScreensSleep", "keyboardApps", "matApps" }

local config = nil
local readConfig -- (spoon) -> sets config from the spoon's fields and DEFAULTS

local state = {
    started = false,
    generation = 0,       -- bumps per helper launch; callbacks from an older one do nothing
    task = nil,
    running = false,
    launchedAt = 0,
    buffer = "",
    seq = 0,              -- last command number sent
    outbox = {},          -- commands the helper hasn't acknowledged yet: { seq, line }
    restarts = 0,
    restartTimer = nil,
    status = "stopped",   -- stopped | building | running | restarting | error
    message = nil,
    appWatcher = nil,
    sleepWatcher = nil,
    apps = {},            -- bundle ID -> running instances
    keyboardHeld = false, -- a keyboardApps app is running
    matHeld = false,      -- a matApps app is running
    power = true,
    mat = { connected = false },
    keyboard = { connected = false },
    firmware = nil,       -- the keyboard's firmware version, once read
    layerFrom = nil,      -- how the last layer change arrived: push | poll | read
    layerAt = nil,        -- when (hs.timer.secondsSinceEpoch)
    pushes = 0,           -- layer changes the keyboard announced
    corrections = 0,      -- layer changes the once-a-second check caught instead
    layer = nil,          -- active keyboard layer, Bazecor numbering (1 = first)
    keyboardColors = {},  -- layer -> "RRGGBB" read from the keyboard
    layerColors = {},     -- keyboardColors with config.layerColors applied
    notices = {},         -- id -> the notify command (replayed if the helper restarts)
    callbacks = {},       -- id -> onDone
    nextId = 0,
    warned = {},
}

local function log(...)
    if obj.logger and obj.logger.d then obj.logger.d(...) end
end

local function now()
    return hs.timer.secondsSinceEpoch()
end

local function num(value, default)
    return type(value) == "number" and value or default
end

local function clamp(value, low, high)
    return math.max(low, math.min(high, value))
end

--------------------------------------------------------------------------------
-- Colors
--------------------------------------------------------------------------------

--- "RRGGBB" for "#RRGGBB", "RRGGBB" or an hs.drawing.color table ({ red, green, blue }
--- from 0 to 1, or { hex = "#RRGGBB" }); nil for anything else.
local function toHex(color)
    if type(color) == "string" then
        local hex = color:gsub("^#", "")
        if hex:match("^%x%x%x%x%x%x$") then return hex:upper() end
        return nil
    end
    if type(color) == "table" then
        if color.hex then return toHex(color.hex) end
        local r, g, b = color.red or 0, color.green or 0, color.blue or 0
        if type(r) ~= "number" or type(g) ~= "number" or type(b) ~= "number" then return nil end
        if color.red == nil and color.green == nil and color.blue == nil then return nil end
        local function byte(v) return math.floor(clamp(v, 0, 1) * 255 + 0.5) end
        return string.format("%02X%02X%02X", byte(r), byte(g), byte(b))
    end
    return nil
end

--- Each layer's underglow color, read from the keyboard: the most used palette color
--- among the underglow LEDs. The Defy's palette is RGBW; white is mixed into R, G and B.
--- Returns { [layer] = "RRGGBB" } with Bazecor numbering (layer 1 first).
local function underglowColors(palette, colormap, brightness)
    local colors = {}
    if type(palette) ~= "table" or type(colormap) ~= "table" then return colors end
    local scale = clamp(num(brightness, 255), 0, 255) / 255
    for layer = 1, #colormap // DEFY_LEDS do
        local offset = (layer - 1) * DEFY_LEDS
        local counts, best, bestCount = {}, nil, 0
        for led = UNDERGLOW_FIRST, UNDERGLOW_LAST do
            local index = colormap[offset + led + 1]
            if type(index) == "number" then
                counts[index] = (counts[index] or 0) + 1
                if counts[index] > bestCount then best, bestCount = index, counts[index] end
            end
        end
        if best then
            local r, g, b, w = palette[best * 4 + 1], palette[best * 4 + 2], palette[best * 4 + 3], palette[best * 4 + 4]
            if type(r) == "number" and type(g) == "number" and type(b) == "number" then
                w = num(w, 0)
                local function channel(v) return math.floor(clamp(v + w, 0, 255) * scale + 0.5) end
                colors[layer] = string.format("%02X%02X%02X", channel(r), channel(g), channel(b))
            end
        end
    end
    return colors
end

--- The underglow brightness the keyboard really uses: the cabled value only while both
--- halves are on the cable (sides 1 and 2), the wireless one otherwise. Firmware that
--- doesn't report the sides gets the cabled value.
local function underglowBrightness(event)
    local sides = event.sides
    if type(sides) == "table" and type(sides[1]) == "number" and type(sides[2]) == "number"
        and not (sides[1] == 1 and sides[2] == 2) and type(event.brightnessWireless) == "number" then
        return event.brightnessWireless
    end
    return num(event.brightness, 255)
end

--- Blend "RRGGBB" toward the gray of the same lightness: saturation 1 leaves it as
--- it is, 0 makes it gray. Mat and keyboard LEDs differ, so this is for matching by eye.
local function desaturate(hex, saturation)
    if saturation >= 1 then return hex end
    local r, g, b = tonumber(hex:sub(1, 2), 16), tonumber(hex:sub(3, 4), 16), tonumber(hex:sub(5, 6), 16)
    local gray = 0.2126 * r + 0.7152 * g + 0.0722 * b
    local function mix(v) return math.floor(clamp(gray + (v - gray) * saturation, 0, 255) + 0.5) end
    return string.format("%02X%02X%02X", mix(r), mix(g), mix(b))
end

--------------------------------------------------------------------------------
-- Helper (build + run)
--------------------------------------------------------------------------------

local function supportDir() return obj.supportDir or (os.getenv("HOME") .. "/Library/Application Support/Hammerspoon/DeskLights") end
local function helperPath() return supportDir() .. "/DeskLightsHelper" end

local function readFile(path)
    local f = io.open(path, "rb")
    if not f then return nil end
    local data = f:read("a")
    f:close()
    return data
end

local function writeFile(path, data)
    local f = io.open(path, "wb")
    if not f then return false end
    f:write(data)
    f:close()
    return true
end

-- Run a command asynchronously; callback(ok, output).
local function run(path, args, callback)
    local task = hs.task.new(path, function(code, stdout, stderr)
        callback(code == 0, (stdout or "") .. (stderr or ""))
    end, args)
    if not task or not task:start() then callback(false, "could not start " .. path) end
    return task
end

local function setStatus(status, message)
    state.status, state.message = status, message
    if status == "error" then obj.logger.e(message) end
end

--- Build the helper if it's missing or its source changed; callback(ok).
local function ensureHelper(callback)
    local source = readFile(HELPER_SOURCE)
    if not source then
        setStatus("error", "DeskLightsHelper.swift is missing from the spoon")
        return callback(false)
    end
    local binary = helperPath()
    local stamp = hs.hash.SHA256(source)
    if readFile(binary .. ".sha256") == stamp and readFile(binary) then return callback(true) end

    setStatus("building", "Building the lights helper (first run only)…")
    log("Building " .. binary)
    run("/bin/mkdir", { "-p", supportDir() }, function(ok, out)
        if not ok then
            setStatus("error", "Could not create " .. supportDir() .. ": " .. out)
            return callback(false)
        end
        run("/usr/bin/xcrun", { "swiftc", "-O", "-swift-version", "5", "-suppress-warnings",
            "-o", binary, HELPER_SOURCE }, function(built, output)
            if not built then
                obj.logger.e("Helper build failed: " .. output)
                setStatus("error", "Couldn't build the lights helper. Install Xcode Command Line Tools: xcode-select --install")
                return callback(false)
            end
            run("/usr/bin/codesign", { "--force", "--sign", "-", binary }, function(signed, signOutput)
                if not signed then
                    setStatus("error", "Couldn't sign the lights helper: " .. signOutput)
                    return callback(false)
                end
                writeFile(binary .. ".sha256", stamp)
                callback(true)
            end)
        end)
    end)
end

-- hs.task:setInput() keeps only the latest input until Hammerspoon writes it out on a
-- later turn, so two sends in a row would lose the first. Every command is numbered and
-- re-sent with the rest of the unacknowledged ones; the helper skips numbers it has
-- already handled and acknowledges the latest.
local MAX_OUTBOX = 200

local function send(message)
    if not (state.task and state.running) then return false end
    state.seq = state.seq + 1
    message.seq = state.seq
    state.outbox[#state.outbox + 1] = { seq = state.seq, line = hs.json.encode(message) }
    if #state.outbox > MAX_OUTBOX then table.remove(state.outbox, 1) end
    local lines = {}
    for i, entry in ipairs(state.outbox) do lines[i] = entry.line end
    local ok, err = pcall(function() state.task:setInput(table.concat(lines, "\n") .. "\n") end)
    if not ok then log("Couldn't talk to the helper: " .. tostring(err)) end
    return ok
end

local function acknowledge(seq)
    local kept = {}
    for _, entry in ipairs(state.outbox) do
        if entry.seq > seq then kept[#kept + 1] = entry end
    end
    state.outbox = kept
end

local function layerList()
    local count = 0
    for layer in pairs(state.layerColors) do
        if type(layer) == "number" and layer > count then count = layer end
    end
    local list = {}
    for layer = 1, count do list[layer] = state.layerColors[layer] or "" end
    return list
end

--- Merge the keyboard's colors with the configured overrides and hand them to the helper.
local function updateLayerColors()
    local colors = {}
    for layer, hex in pairs(state.keyboardColors) do colors[layer] = hex end
    for layer, color in pairs(config and config.layerColors or {}) do
        if type(layer) == "number" and layer >= 1 then
            colors[layer] = toHex(color) or (color == false and "000000") or colors[layer]
        end
    end
    for layer, hex in pairs(colors) do colors[layer] = desaturate(hex, config and config.saturation or 1) end
    state.layerColors = colors
    send({ cmd = "layers", colors = layerList() })
end

local function handleEvent(event)
    local kind = event.event
    if kind == "ack" then
        acknowledge(num(event.seq, 0))
    elseif kind == "mat" then
        state.mat = { connected = event.connected == true, name = event.name, error = event.error }
        if event.connected then
            log("Mat connected: " .. tostring(event.name))
        elseif event.error == "not-permitted" then
            if not state.warned.permission then
                state.warned.permission = true
                obj.logger.e("macOS blocked access to the mat: allow Hammerspoon in System Settings > Privacy & Security > Input Monitoring, then reload Hammerspoon")
                hs.alert.show("DeskLights: allow Hammerspoon under Input Monitoring, then reload, to light the mat", 6)
            end
        elseif event.error then
            obj.logger.e("Mat: " .. tostring(event.error))
        end
    elseif kind == "colors" then
        local brightness = config.followKeyboardBrightness and underglowBrightness(event) or 255
        state.keyboardColors = underglowColors(event.palette, event.colormap, brightness)
        state.firmware = event.version
        log("Read the keyboard's colors (firmware " .. tostring(event.version) .. ")")
        updateLayerColors()
    elseif kind == "keyboard" then
        local following = type(event.following) == "string" and event.following or nil
        state.keyboard = { connected = following ~= nil, following = following, secureInput = event.secureInput == true }
        log("Following the keyboard's layer: " .. tostring(following or "no")
            .. (event.secureInput == true and " (Secure Keyboard Entry is on)" or ""))
    elseif kind == "layer" then
        state.layer = num(event.layer, 0) + 1
        state.layerFrom, state.layerAt = event.from, now()
        if event.from == "push" then state.pushes = state.pushes + 1 end
        if event.from == "check" then
            state.corrections = state.corrections + 1
            obj.logger.w(string.format("Caught a layer change the keyboard's announcements missed (layer %d)", state.layer))
        end
    elseif kind == "done" then
        local id = event.id
        local onDone = state.callbacks[id]
        state.notices[id], state.callbacks[id] = nil, nil
        if type(onDone) == "function" then
            local ok, err = pcall(onDone, id)
            if not ok then obj.logger.e("onDone failed: " .. tostring(err)) end
        end
    elseif kind == "stats" then
        local parts = {}
        for key, value in pairs(event) do
            if key ~= "event" and key ~= "seq" then parts[#parts + 1] = key .. "=" .. tostring(value) end
        end
        table.sort(parts)
        state.stats = event
        print("DeskLights: " .. table.concat(parts, " "))
    elseif kind == "log" then
        log("helper: " .. tostring(event.message))
    end
end

local function onOutput(stdout, stderr)
    if stderr and stderr ~= "" then log("helper: " .. stderr) end
    state.buffer = state.buffer .. (stdout or "")
    while true do
        local newline = state.buffer:find("\n", 1, true)
        if not newline then break end
        local line = state.buffer:sub(1, newline - 1)
        state.buffer = state.buffer:sub(newline + 1)
        if line ~= "" then
            local ok, event = pcall(hs.json.decode, line)
            if ok and type(event) == "table" then handleEvent(event) end
        end
    end
end

local function settings()
    return {
        poll = config.pollInterval, fade = config.fade, layerDelay = config.layerDelay, brightness = config.brightness,
        power = state.power, keyboard = not state.keyboardHeld, mat = not state.matHeld,
    }
end

local launch
launch = function()
    state.restartTimer = nil
    if not state.started then return end
    state.generation = state.generation + 1
    local generation = state.generation
    local task = hs.task.new(helperPath(), function(code)
        if generation ~= state.generation then return end
        state.task, state.running = nil, false
        state.mat, state.keyboard = { connected = false }, { connected = false }
        if not state.started then return end
        if now() - state.launchedAt > 60 then state.restarts = 0 end
        state.restarts = state.restarts + 1
        local delay = math.min(30, 2 ^ math.min(state.restarts, 5))
        setStatus("restarting", string.format("The lights helper stopped (exit %s); restarting in %ds", tostring(code), delay))
        obj.logger.w(state.message)
        state.restartTimer = hs.timer.doAfter(delay, launch)
    end, function(_, stdout, stderr)
        if generation ~= state.generation then return false end
        onOutput(stdout, stderr)
        return true
    end, {})
    state.task, state.buffer, state.outbox, state.launchedAt = task, "", {}, now()
    if not task or not task:start() then
        state.task = nil
        setStatus("error", "Couldn't start the lights helper")
        return
    end
    state.running = true
    setStatus("running")
    local start = settings()
    start.cmd = "start"
    send(start)
    if next(state.layerColors) then send({ cmd = "layers", colors = layerList() }) end
    for _, message in pairs(state.notices) do send(message) end
end

local function sendSettings()
    local message = settings()
    message.cmd = "config"
    send(message)
end

--------------------------------------------------------------------------------
-- Watchers: apps that own a device, screen sleep
--------------------------------------------------------------------------------

local function anyRunning(bundleIDs)
    for _, id in ipairs(bundleIDs or {}) do
        if (state.apps[id] or 0) > 0 then return true end
    end
    return false
end

local function updateHolds()
    local keyboardHeld, matHeld = anyRunning(config.keyboardApps), anyRunning(config.matApps)
    if keyboardHeld ~= state.keyboardHeld or matHeld ~= state.matHeld then
        state.keyboardHeld, state.matHeld = keyboardHeld, matHeld
        log(string.format("Keyboard %s, mat %s", keyboardHeld and "released for another app" or "in use",
            matHeld and "released for another app" or "in use"))
        sendSettings()
    end
end

local function watched(bundleID)
    for _, list in ipairs({ config.keyboardApps or {}, config.matApps or {} }) do
        for _, id in ipairs(list) do if id == bundleID then return true end end
    end
    return false
end

local function scanApps()
    state.apps = {}
    for _, app in ipairs(hs.application.runningApplications() or {}) do
        local ok, id = pcall(function() return app:bundleID() end)
        if ok and id and watched(id) then state.apps[id] = (state.apps[id] or 0) + 1 end
    end
end

local function onAppEvent(_, event, app)
    local w = hs.application.watcher
    if event ~= w.launched and event ~= w.terminated then return end
    local ok, id = pcall(function() return app and app:bundleID() end)
    if not ok or not id or not watched(id) then return end
    local count = state.apps[id] or 0
    state.apps[id] = event == w.launched and count + 1 or math.max(0, count - 1)
    updateHolds()
end

local function setPower(on)
    if state.power == on then return end
    state.power = on
    sendSettings()
end

local function onSleepEvent(event)
    local w = hs.caffeinate.watcher
    if event == w.screensDidSleep or event == w.systemWillSleep then
        if config.offWhenScreensSleep then setPower(false) end
    elseif event == w.screensDidWake or event == w.screensDidUnlock then
        setPower(true)
    end
end

--------------------------------------------------------------------------------
-- Spoon API
--------------------------------------------------------------------------------

readConfig = function(spoon)
    config = {}
    for _, key in ipairs(OPTIONS) do
        local value = spoon[key]
        if value == nil then value = DEFAULTS[key] end
        config[key] = value
    end
    config.pollInterval = clamp(num(config.pollInterval, DEFAULTS.pollInterval), 0.01, 5)
    config.fade = clamp(num(config.fade, DEFAULTS.fade), 0, 5)
    config.layerDelay = clamp(num(config.layerDelay, DEFAULTS.layerDelay), 0, 2)
    config.brightness = clamp(num(config.brightness, DEFAULTS.brightness), 0, 1)
    config.saturation = clamp(num(config.saturation, DEFAULTS.saturation), 0, 1)
    if type(config.layerColors) ~= "table" then config.layerColors = {} end
end

function obj:init()
    return self
end

--- Set several options at once (same names as the fields). While running, the new
--- settings apply right away, e.g. :configure({ layerDelay = 0.08 }) to tune the sync.
function obj:configure(options)
    for key, value in pairs(options or {}) do self[key] = value end
    if state.started then
        readConfig(self)
        updateHolds()
        sendSettings()
        updateLayerColors()
    end
    return self
end

function obj:start()
    if state.started then self:stop() end
    readConfig(self)

    state.started = true
    state.power = true
    state.warned = {}
    scanApps()
    state.keyboardHeld, state.matHeld = anyRunning(config.keyboardApps), anyRunning(config.matApps)
    state.layerColors = {}
    updateLayerColors() -- overrides apply before the keyboard answers

    state.appWatcher = hs.application.watcher.new(onAppEvent)
    state.appWatcher:start()
    state.sleepWatcher = hs.caffeinate.watcher.new(onSleepEvent)
    state.sleepWatcher:start()

    ensureHelper(function(ok)
        if ok and state.started and not state.task then launch() end
    end)
    return self
end

function obj:stop()
    if state.calibration then
        if state.calibration.idle then state.calibration.idle:stop() end
        if state.calibration.alert then hs.alert.closeSpecific(state.calibration.alert) end
        pcall(function() state.calibration.modal:delete() end)
        state.calibration = nil
    end
    state.started = false
    state.generation = state.generation + 1
    if state.restartTimer then pcall(function() state.restartTimer:stop() end) end
    state.restartTimer = nil
    for _, key in ipairs({ "appWatcher", "sleepWatcher" }) do
        if state[key] then pcall(function() state[key]:stop() end) end
        state[key] = nil
    end
    if state.task then pcall(function() state.task:terminate() end) end
    state.task, state.running = nil, false
    state.mat, state.keyboard, state.layer = { connected = false }, { connected = false }, nil
    setStatus("stopped")
    return self
end

--- Light the mat up as a notification until it's cleared or runs its course.
--- options: color ("#RRGGBB" or an hs.drawing.color table; default white),
--- effect ("pulse" (default), "flash", "chase" or "solid"), period (seconds per cycle),
--- duration (seconds) or count (cycles) - neither means until :clear(id),
--- priority (the highest shows; ties go to the newest), id (reuse to replace one),
--- onDone (function(id), called when it ends by itself). A string is taken as the color.
--- Returns the notification's id.
function obj:notify(options)
    if type(options) == "string" then options = { color = options } end
    options = options or {}
    local color = toHex(options.color or "#FFFFFF")
    if not color then error("DeskLights:notify: color must be \"#RRGGBB\" or an hs.drawing.color table", 2) end
    local effect = options.effect or "pulse"
    if not EFFECTS[effect] then error("DeskLights:notify: effect must be pulse, flash, chase or solid", 2) end
    local id = options.id ~= nil and tostring(options.id) or nil
    if not id then
        state.nextId = state.nextId + 1
        id = "notification-" .. state.nextId
    end
    local message = {
        cmd = "notify", id = id, effect = effect, color = color,
        period = num(options.period, EFFECTS[effect]),
        duration = num(options.duration, nil), count = num(options.count, nil),
        priority = num(options.priority, 0),
    }
    state.notices[id], state.callbacks[id] = message, options.onDone
    send(message)
    return id
end

--- Clear one notification by id, or every notification when id is nil.
function obj:clear(id)
    if id == nil then
        state.notices, state.callbacks = {}, {}
        send({ cmd = "clear" })
    else
        id = tostring(id)
        state.notices[id], state.callbacks[id] = nil, nil
        send({ cmd = "clear", id = id })
    end
    return self
end

--- Re-read the keyboard's layer colors (they're also read whenever it connects and
--- after Bazecor quits).
function obj:refresh()
    send({ cmd = "refresh" })
    return self
end

--- Print what the helper has seen to the console: input reports from the keyboard,
--- layer announcements, layer checks and the corrections they made, Secure Keyboard
--- Entry, and so on.
function obj:diagnose()
    if not send({ cmd = "stats" }) then print("DeskLights: the helper isn't running (" .. tostring(state.status) .. ")") end
    return self
end

--- Match the mat to the keyboard by eye: the arrow keys change brightness (←/→) and
--- saturation (↓/↑) live; Return keeps the result (printed to the console and copied
--- as a line for init.lua), Escape puts the previous values back. It also keeps them
--- and lets go of the arrow keys after 30 seconds without a press.
function obj:calibrate()
    if state.calibration or not state.started then return self end
    local before = { brightness = config.brightness, saturation = config.saturation }
    local modal = hs.hotkey.modal.new()
    local calibration = { modal = modal }
    state.calibration = calibration
    local function line()
        return string.format("spoon.DeskLights:configure({ brightness = %.2f, saturation = %.2f })",
            config.brightness, config.saturation)
    end
    local function show()
        if calibration.alert then hs.alert.closeSpecific(calibration.alert) end
        calibration.alert = hs.alert.show(string.format(
            "DeskLights: brightness %.2f, saturation %.2f\n←/→ brightness  ↓/↑ saturation  ⏎ keep  esc undo",
            config.brightness, config.saturation), 600)
    end
    local finish
    local function waitForKeys()
        if calibration.idle then calibration.idle:stop() end
        calibration.idle = hs.timer.doAfter(30, function() finish(true) end)
    end
    local function change(key, delta)
        self:configure({ [key] = clamp(math.floor((config[key] + delta) * 100 + 0.5) / 100, 0, 1) })
        show()
        waitForKeys()
    end
    finish = function(keep)
        if state.calibration ~= calibration then return end
        if calibration.idle then calibration.idle:stop() end
        if calibration.alert then hs.alert.closeSpecific(calibration.alert) end
        modal:delete()
        state.calibration = nil
        if keep then
            hs.pasteboard.setContents(line())
            print("DeskLights: " .. line() .. "  (copied)")
            hs.alert.show("DeskLights: kept, and copied the line for init.lua", 3)
        else
            self:configure(before)
        end
    end
    modal:bind({}, "left", function() change("brightness", -0.05) end, nil, function() change("brightness", -0.05) end)
    modal:bind({}, "right", function() change("brightness", 0.05) end, nil, function() change("brightness", 0.05) end)
    modal:bind({}, "down", function() change("saturation", -0.05) end, nil, function() change("saturation", -0.05) end)
    modal:bind({}, "up", function() change("saturation", 0.05) end, nil, function() change("saturation", 0.05) end)
    modal:bind({}, "return", function() finish(true) end)
    modal:bind({}, "escape", function() finish(false) end)
    modal:enter()
    show()
    waitForKeys()
    return self
end

--- Play every effect once, to see how notifications look.
function obj:preview()
    local steps = {
        { effect = "pulse", color = "#FF3B30", count = 2 },
        { effect = "flash", color = "#FFCC00", count = 4 },
        { effect = "chase", color = "#FFFFFF", count = 2 },
    }
    local function play(index)
        local step = steps[index]
        if not step then return end
        step.id, step.onDone = "preview", function() play(index + 1) end
        self:notify(step)
    end
    play(1)
    return self
end

--- What the spoon sees: { status, message, mat, keyboard, following ("push" or "poll"),
--- secureInput, firmware, layer, color, layerColors, layerFrom ("push", "poll", "read" or
--- "check"), layerAge (seconds since the last layer change), pushes, corrections,
--- keyboardReleased, matReleased }.
function obj:status()
    local colors = {}
    for layer, hex in pairs(state.layerColors) do colors[layer] = "#" .. hex end
    return {
        status = state.status, message = state.message,
        mat = state.mat.connected, keyboard = state.keyboard.connected, following = state.keyboard.following,
        secureInput = state.keyboard.secureInput == true,
        firmware = state.firmware, layerFrom = state.layerFrom, pushes = state.pushes, corrections = state.corrections,
        layerAge = state.layerAt and math.floor((now() - state.layerAt) * 10 + 0.5) / 10 or nil,
        layer = state.layer, color = state.layer and colors[state.layer] or nil, layerColors = colors,
        keyboardReleased = state.keyboardHeld, matReleased = state.matHeld,
    }
end

-- Exposed for tests.
obj._internal = {
    toHex = toHex, underglowColors = underglowColors, underglowBrightness = underglowBrightness, desaturate = desaturate,
    state = state,
    defaults = DEFAULTS,
    handleEvent = handleEvent,
}

-- Public configuration (set before :start(); see DEFAULTS above for meanings)
for key, value in pairs(DEFAULTS) do obj[key] = value end

return obj
