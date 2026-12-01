-- DeskLights: Razer mat synced with a Dygma keyboard's layer, plus notifications.

local mock = require("mock_hs")
local json = require("json")

local BAZECOR, SYNAPSE = "com.dygmalab.bazecor", "com.razer.synapse"

-- A Defy-shaped palette (16 RGBW colors) and colormap (178 LEDs per layer).
local function palette()
    local colors = {
        { 255, 196, 0, 0 }, { 0, 254, 24, 0 }, { 0, 0, 0, 255 }, { 231, 255, 0, 0 },
        { 0, 254, 234, 0 }, { 0, 52, 255, 0 }, { 255, 0, 232, 0 }, { 0, 77, 168, 87 },
        { 125, 0, 235, 19 },
    }
    local flat = {}
    for i = 1, 16 do
        local c = colors[i] or { 0, 0, 0, 0 }
        for _, v in ipairs(c) do flat[#flat + 1] = v end
    end
    return flat
end

-- layers: list of { keys = index, underglow = index, status = index? }
local function colormap(layers)
    local map = {}
    for _, layer in ipairs(layers) do
        for led = 0, 177 do
            local value = led < 70 and (layer.keys or 0) or (led == 177 and (layer.status or layer.underglow)) or layer.underglow
            map[#map + 1] = value
        end
    end
    return map
end

local THREE_LAYERS = colormap({ { underglow = 4 }, { underglow = 3, status = 7 }, { underglow = 8, keys = 2 } })

-- World with DeskLights started against a scripted helper.
local function setup(opts)
    opts = opts or {}
    local world = mock.new()
    for _, id in ipairs(opts.running or {}) do world:addApp({ bundleID = id, name = id }) end

    local dir = os.tmpname()
    os.remove(dir)
    os.execute("mkdir -p '" .. dir .. "'")

    world.builds, world.helpers = 0, {}
    world.commands.mkdir = function(args)
        for _, path in ipairs(args) do if path ~= "-p" then os.execute("mkdir -p '" .. path .. "'") end end
        return 0
    end
    world.commands.xcrun = function(args)
        world.builds = world.builds + 1
        if opts.buildFails then return 1, "", "xcrun: error: invalid active developer path" end
        for i, a in ipairs(args) do
            if a == "-o" then
                local f = assert(io.open(args[i + 1], "wb"))
                f:write("binary")
                f:close()
            end
        end
        return 0
    end
    world.commands.codesign = function() return 0 end
    world.services.DeskLightsHelper = function(task) world.helpers[#world.helpers + 1] = task end

    local spoon = loadSpoon("DeskLights")
    spoon.supportDir = dir
    for k, v in pairs(opts.config or {}) do spoon[k] = v end
    if not opts.noStart then
        spoon:start()
        world:advance(0) -- build + launch
    end
    return world, spoon, spoon._internal
end

local function helper(world) return world.helpers[#world.helpers] end

-- Commands the (current) helper received, decoded, each once: like the helper, skip
-- re-sent commands whose seq was already seen.
local function sent(world, task)
    world:advance(0) -- Hammerspoon writes task input on a later turn
    local out, seen = {}, {}
    for _, chunk in ipairs((task or helper(world)).input) do
        for piece in chunk:gmatch("[^\n]+") do
            local message = json.decode(piece)
            if not (message.seq and seen[message.seq]) then
                if message.seq then seen[message.seq] = true end
                out[#out + 1] = message
            end
        end
    end
    return out
end

local function last(world, cmd)
    local found
    for _, message in ipairs(sent(world)) do if message.cmd == cmd then found = message end end
    return found
end

local function count(world, cmd)
    local n = 0
    for _, message in ipairs(sent(world)) do if message.cmd == cmd then n = n + 1 end end
    return n
end

local function emit(world, event)
    helper(world):emit(json.encode(event) .. "\n")
end

local function connectKeyboard(world, fields)
    local event = { event = "colors", port = "/dev/cu.usbmodem1", version = "v2.6.0", palette = palette(),
        colormap = THREE_LAYERS, brightness = 255 }
    for k, v in pairs(fields or {}) do event[k] = v end
    emit(world, event)
    emit(world, { event = "keyboard", following = "push" })
end

describe("DeskLights colors", function()
    mock.new()
    local internal = loadSpoon("DeskLights")._internal

    it("reads #RRGGBB, RRGGBB and hs.drawing.color tables", function()
        eq(internal.toHex("#00feea"), "00FEEA")
        eq(internal.toHex("E7FF00"), "E7FF00")
        eq(internal.toHex({ red = 1, green = 0, blue = 0.5 }), "FF0080")
        eq(internal.toHex({ hex = "#123abc" }), "123ABC")
        eq(internal.toHex({ red = 2, green = -1, blue = 0 }), "FF0000")
    end)

    it("rejects anything else", function()
        falsy(internal.toHex("#12345"))
        falsy(internal.toHex("red"))
        falsy(internal.toHex({}))
        falsy(internal.toHex(42))
    end)

    it("takes each layer's most used underglow color from the palette", function()
        local colors = internal.underglowColors(palette(), THREE_LAYERS, 255)
        eq(colors[1], "00FEEA")
        eq(colors[2], "E7FF00", "the status LED (177) doesn't count")
        eq(colors[3], "9013FE", "white is mixed into red, green and blue")
        falsy(colors[4])
    end)

    it("goes with the majority when the underglow mixes colors", function()
        local map = colormap({ { underglow = 4 } })
        for led = 71, 100 do map[led] = 1 end -- 30 LEDs in color 1, 77 in color 4
        eq(internal.underglowColors(palette(), map, 255)[1], "00FEEA")
    end)

    it("dims the colors with the keyboard's underglow brightness", function()
        eq(internal.underglowColors(palette(), THREE_LAYERS, 128)[1], "007F75")
    end)

    it("uses the brightness the keyboard really uses: cabled only with both halves on the cable", function()
        local b = internal.underglowBrightness
        eq(b({ brightness = 255, brightnessWireless = 125, sides = { 1, 2 } }), 255)
        eq(b({ brightness = 255, brightnessWireless = 125, sides = { 1, 0 } }), 125)
        eq(b({ brightness = 255, brightnessWireless = 125, sides = { 3, 4 } }), 125)
        eq(b({ brightness = 255, brightnessWireless = 125 }), 255, "firmware that doesn't say")
        eq(b({}), 255)
    end)

    it("desaturates toward the gray of the same lightness", function()
        eq(internal.desaturate("00FEEA", 1), "00FEEA")
        eq(internal.desaturate("00FEEA", 0), "C7C7C7")
        eq(internal.desaturate("00FEEA", 0.5), "63E2D8")
        eq(internal.desaturate("000000", 0.3), "000000")
    end)

    it("copes with missing or short data", function()
        eq(next(internal.underglowColors(nil, nil, 255)), nil)
        eq(next(internal.underglowColors(palette(), { 1, 2, 3 }, 255)), nil)
        local map = colormap({ { underglow = 15 } })
        eq(internal.underglowColors({ 1, 2, 3, 4 }, map, 255)[1], nil, "palette index out of range")
    end)
end)

describe("DeskLights helper", function()
    it("builds the helper once, then launches it with the settings", function()
        local world, spoon = setup()
        eq(world.builds, 1)
        truthy(helper(world), "helper launched")
        local start = sent(world)[1]
        eq(start.cmd, "start")
        eq(start.poll, 0.03)
        eq(start.fade, 0.08)
        eq(start.layerDelay, 0.05)
        eq(start.brightness, 1)
        eq(start.power, true)
        eq(start.keyboard, true)
        eq(start.mat, true)
        eq(spoon:status().status, "running")

        spoon:stop()
        spoon:start()
        world:advance(0)
        eq(world.builds, 1, "no rebuild while the source is unchanged")
        eq(#world.helpers, 2)
    end)

    it("reports a failed build instead of launching", function()
        local world, spoon = setup({ buildFails = true })
        eq(#world.helpers, 0)
        eq(spoon:status().status, "error")
        contains(spoon:status().message, "xcode-select --install")
    end)

    it("restarts a helper that stops, with the colors and notifications it had", function()
        local world, spoon = setup()
        connectKeyboard(world)
        spoon:notify({ id = "build", color = "#FF0000" })
        helper(world):exit(1)
        eq(spoon:status().status, "restarting")
        world:advance(1.9)
        eq(#world.helpers, 1, "waits before restarting")
        world:advance(0.2)
        eq(#world.helpers, 2)
        eq(sent(world)[1].cmd, "start")
        eq(last(world, "layers").colors[1], "00FEEA")
        eq(last(world, "notify").id, "build")
    end)

    it("backs off when the helper keeps stopping", function()
        local world = setup()
        helper(world):exit(1)
        world:advance(2)
        helper(world):exit(1)
        world:advance(3.9)
        eq(#world.helpers, 2, "the second restart waits 4s")
        world:advance(0.2)
        eq(#world.helpers, 3)
    end)

    it("stops the helper on stop and doesn't restart it", function()
        local world, spoon = setup()
        local task = helper(world)
        spoon:stop()
        truthy(task.terminated)
        world:advance(60)
        eq(#world.helpers, 1)
        eq(spoon:status().status, "stopped")
    end)

    it("delivers every command, even several sent at once", function()
        local world, spoon = setup()
        local first = spoon:notify({ color = "#FF0000" })
        local second = spoon:notify({ color = "#00FF00" })
        spoon:clear(first)
        local ids = {}
        for _, message in ipairs(sent(world)) do
            if message.cmd ~= "start" then ids[#ids + 1] = message.cmd .. ":" .. message.id end
        end
        eq(table.concat(ids, ","), "notify:" .. first .. ",notify:" .. second .. ",clear:" .. first)
    end)

    it("numbers commands and stops re-sending what the helper acknowledged", function()
        local world, spoon = setup()
        local start = sent(world)[1]
        eq(start.seq, 1)
        emit(world, { event = "ack", seq = start.seq })
        spoon:notify({ color = "#FF0000" })
        world:advance(0)
        local input = helper(world).input
        local written = input[#input]
        falsy(written:find('"start"', 1, true), "acknowledged start isn't re-sent")
        contains(written, '"notify"')
        eq(last(world, "notify").seq, 2)
    end)

    it("restarts cleanly in the same session", function()
        local world, spoon = setup()
        connectKeyboard(world)
        spoon:stop()
        spoon:start()
        world:advance(0)
        eq(#world.helpers, 2)
        local messages = sent(world)
        eq(messages[1].cmd, "start", "start reaches the new helper first")
        eq(last(world, "layers").colors[1], "00FEEA")
    end)

    it("reads events split across output chunks", function()
        local world, spoon = setup()
        helper(world):emit('{"event":"layer",')
        eq(spoon:status().layer, nil)
        helper(world):emit('"layer":2}\n{"event":"mat","connected":true}\n')
        eq(spoon:status().layer, 3, "Bazecor numbering")
        eq(spoon:status().mat, true)
    end)
end)

describe("DeskLights sync", function()
    it("hands the keyboard's layer colors to the helper", function()
        local world, spoon = setup()
        connectKeyboard(world)
        local colors = last(world, "layers").colors
        eq(#colors, 3)
        eq(colors[1], "00FEEA")
        eq(colors[2], "E7FF00")
        eq(colors[3], "9013FE")
        emit(world, { event = "layer", layer = 1 })
        local status = spoon:status()
        eq(status.keyboard, true)
        eq(status.following, "push")
        eq(status.firmware, "v2.6.0")
        eq(status.layer, 2)
        eq(status.color, "#E7FF00")
    end)

    it("applies per-layer overrides (Bazecor numbering), false for off", function()
        local world = setup({ config = { layerColors = { [2] = "#FF0000", [3] = false, [5] = { red = 0, green = 0, blue = 1 } } } })
        connectKeyboard(world)
        local colors = last(world, "layers").colors
        eq(colors[1], "00FEEA")
        eq(colors[2], "FF0000")
        eq(colors[3], "000000")
        eq(colors[4], "", "unknown")
        eq(colors[5], "0000FF")
    end)

    it("sends overrides before the keyboard answers", function()
        local world = setup({ config = { layerColors = { [1] = "#112233" } } })
        eq(last(world, "layers").colors[1], "112233")
    end)

    it("follows the keyboard's underglow brightness unless told not to", function()
        local world = setup()
        connectKeyboard(world, { brightness = 128 })
        eq(last(world, "layers").colors[1], "007F75")

        world = setup({ config = { followKeyboardBrightness = false } })
        connectKeyboard(world, { brightness = 128 })
        eq(last(world, "layers").colors[1], "00FEEA")
    end)

    it("dims with the wireless brightness when a half isn't on the cable", function()
        local world = setup()
        connectKeyboard(world, { brightness = 255, brightnessWireless = 128, sides = { 1, 0 } })
        eq(last(world, "layers").colors[1], "007F75")
    end)

    it("reports Secure Keyboard Entry and layer changes the check caught", function()
        local world, spoon = setup()
        connectKeyboard(world)
        emit(world, { event = "keyboard", following = "poll", secureInput = true })
        eq(spoon:status().secureInput, true)
        eq(spoon:status().following, "poll")
        emit(world, { event = "layer", layer = 2, from = "check" })
        eq(spoon:status().corrections, 1)
        eq(spoon:status().layerFrom, "check")
        emit(world, { event = "layer", layer = 1, from = "push" })
        eq(spoon:status().pushes, 1)
        eq(spoon:status().corrections, 1)
    end)

    it("keeps the last colors when the keyboard goes away", function()
        local world, spoon = setup()
        connectKeyboard(world)
        local before = count(world, "layers")
        helper(world):emit('{"event":"keyboard","following":null}\n')
        eq(count(world, "layers"), before)
        eq(spoon:status().keyboard, false)
        eq(spoon:status().following, nil)
        eq(spoon:status().layerColors[1], "#00FEEA")
    end)

    it("applies new settings right away while running", function()
        local world, spoon = setup()
        connectKeyboard(world)
        spoon:configure({ layerDelay = 0.12, layerColors = { [1] = "#123456" } })
        eq(last(world, "config").layerDelay, 0.12)
        eq(last(world, "layers").colors[1], "123456")
        eq(#world.helpers, 1, "no restart")
    end)

    it("clamps settings", function()
        local world = setup({ config = { pollInterval = 0, brightness = 3, fade = -1, layerDelay = 9 } })
        local start = sent(world)[1]
        eq(start.poll, 0.01)
        eq(start.brightness, 1)
        eq(start.fade, 0)
        eq(start.layerDelay, 2)
    end)
end)

describe("DeskLights devices in use elsewhere", function()
    it("leaves the keyboard alone while Bazecor is open", function()
        local world = setup({ running = { BAZECOR } })
        eq(sent(world)[1].keyboard, false)
        local appWatcher = world.watchers[1]
        local bazecor = world.appList[1]
        appWatcher.fn("Bazecor", hs.application.watcher.terminated, bazecor)
        eq(last(world, "config").keyboard, true)
        appWatcher.fn("Bazecor", hs.application.watcher.launched, bazecor)
        eq(last(world, "config").keyboard, false)
    end)

    it("leaves the mat alone while Razer Synapse is open", function()
        local world = setup()
        local synapse = world:addApp({ bundleID = SYNAPSE, name = "Razer Synapse" })
        world.watchers[1].fn("Razer Synapse", hs.application.watcher.launched, synapse)
        local config = last(world, "config")
        eq(config.mat, false)
        eq(config.keyboard, true)
    end)

    it("ignores other apps", function()
        local world = setup()
        local other = world:addApp({ bundleID = "com.example.editor", name = "Editor" })
        world.watchers[1].fn("Editor", hs.application.watcher.launched, other)
        eq(last(world, "config"), nil)
    end)
end)

describe("DeskLights power", function()
    it("turns the mat off while the screens sleep", function()
        local world = setup()
        local sleepWatcher = world.watchers[2]
        local w = hs.caffeinate.watcher
        sleepWatcher.fn(w.screensDidSleep)
        eq(last(world, "config").power, false)
        sleepWatcher.fn(w.screensDidWake)
        eq(last(world, "config").power, true)
        sleepWatcher.fn(w.systemWillSleep)
        eq(last(world, "config").power, false)
        sleepWatcher.fn(w.systemDidWake) -- dark wakes don't light the mat
        eq(last(world, "config").power, false)
        sleepWatcher.fn(w.screensDidUnlock)
        eq(last(world, "config").power, true)
    end)

    it("can stay on while the screens sleep", function()
        local world = setup({ config = { offWhenScreensSleep = false } })
        world.watchers[2].fn(hs.caffeinate.watcher.screensDidSleep)
        eq(last(world, "config"), nil)
    end)
end)

describe("DeskLights notifications", function()
    it("sends a pulse by default and returns its id", function()
        local world, spoon = setup()
        local id = spoon:notify({ color = "#ff3b30" })
        local notice = last(world, "notify")
        eq(notice.id, id)
        eq(notice.effect, "pulse")
        eq(notice.color, "FF3B30")
        eq(notice.period, 1.6)
        eq(notice.priority, 0)
        falsy(notice.duration)
        falsy(notice.count)
        truthy(spoon:notify("#00FF00") ~= id, "ids are unique")
        eq(last(world, "notify").color, "00FF00")
    end)

    it("passes effect, timing and priority through", function()
        local world, spoon = setup()
        spoon:notify({ id = "meeting", color = { red = 1, green = 1, blue = 1 }, effect = "chase", period = 2,
            count = 3, priority = 5 })
        local notice = last(world, "notify")
        eq(notice.id, "meeting")
        eq(notice.effect, "chase")
        eq(notice.color, "FFFFFF")
        eq(notice.period, 2)
        eq(notice.count, 3)
        eq(notice.priority, 5)
        spoon:notify({ color = "#FFFFFF", effect = "flash", duration = 4 })
        eq(last(world, "notify").period, 0.5)
        eq(last(world, "notify").duration, 4)
    end)

    it("rejects bad colors and effects", function()
        local _, spoon = setup()
        falsy(pcall(function() spoon:notify({ color = "red" }) end))
        falsy(pcall(function() spoon:notify({ color = "#FF0000", effect = "strobe" }) end))
    end)

    it("calls onDone when a notification ends by itself", function()
        local world, spoon = setup()
        local finished
        local id = spoon:notify({ color = "#FF0000", count = 2, onDone = function(doneId) finished = doneId end })
        emit(world, { event = "done", id = id })
        eq(finished, id)
    end)

    it("clears one notification or all of them", function()
        local world, spoon = setup()
        local called = false
        local id = spoon:notify({ color = "#FF0000", onDone = function() called = true end })
        spoon:clear(id)
        eq(last(world, "clear").id, id)
        emit(world, { event = "done", id = id })
        falsy(called, "a cleared notification doesn't call onDone")
        spoon:clear()
        eq(last(world, "clear").id, nil)
    end)

    it("keeps notifications made before the helper is up", function()
        local world, spoon = setup({ noStart = true })
        spoon:start() -- helper is still building
        local id = spoon:notify({ color = "#FF0000" })
        world:advance(0)
        eq(last(world, "notify").id, id)
    end)

    it("previews every effect, one after another", function()
        local world, spoon = setup()
        spoon:preview()
        eq(last(world, "notify").effect, "pulse")
        emit(world, { event = "done", id = "preview" })
        eq(last(world, "notify").effect, "flash")
        emit(world, { event = "done", id = "preview" })
        eq(last(world, "notify").effect, "chase")
        emit(world, { event = "done", id = "preview" })
        eq(count(world, "notify"), 3)
    end)
end)

describe("DeskLights calibration", function()
    it("desaturates the layer colors, overrides included, but not notifications", function()
        local world, spoon = setup({ config = { saturation = 0.5, layerColors = { [2] = "#FF0000" } } })
        connectKeyboard(world)
        eq(last(world, "layers").colors[1], "63E2D8")
        eq(last(world, "layers").colors[2], "9B1B1B")
        spoon:notify({ color = "#FF0000" })
        eq(last(world, "notify").color, "FF0000")
    end)

    it("tunes brightness and saturation live with the arrow keys and keeps them", function()
        local world, spoon = setup()
        connectKeyboard(world)
        spoon:calibrate()
        world:pressModal("left")
        world:pressModal("left")
        world:pressModal("down")
        eq(last(world, "config").brightness, 0.9)
        eq(last(world, "layers").colors[1], "0AFBE8")
        world:pressModal("return")
        eq(world.activeModal, nil, "calibration is over")
        eq(world.clipboard, "spoon.DeskLights:configure({ brightness = 0.90, saturation = 0.95 })")
        eq(spoon:status().layerColors[1], "#0AFBE8")
    end)

    it("puts the previous values back on Escape", function()
        local world, spoon = setup()
        connectKeyboard(world)
        spoon:calibrate()
        world:pressModal("left")
        world:pressModal("down")
        world:pressModal("escape")
        eq(last(world, "config").brightness, 1)
        eq(last(world, "layers").colors[1], "00FEEA")
        eq(world.clipboard, nil)
        eq(spoon.brightness, 1)
    end)

    it("keeps the values and lets go of the arrow keys after 30 idle seconds", function()
        local world, spoon = setup()
        spoon:calibrate()
        world:pressModal("left")
        world:advance(29)
        truthy(world.activeModal, "still calibrating")
        world:advance(1.5)
        eq(world.activeModal, nil)
        contains(world.clipboard, "brightness = 0.95")
    end)

    it("stays within 0..1 and ends when the spoon stops", function()
        local world, spoon = setup()
        spoon:calibrate()
        world:pressModal("right")
        world:pressModal("up")
        local start = sent(world)[1]
        eq(start.brightness, 1)
        falsy(last(world, "config") and last(world, "config").brightness > 1)
        spoon:stop()
        eq(world.activeModal, nil)
    end)
end)

describe("DeskLights diagnose", function()
    it("asks the helper for its counters and prints them", function()
        local world, spoon = setup()
        spoon:diagnose()
        eq(last(world, "stats").cmd, "stats")
        local printed = {}
        local realPrint = print
        print = function(text) printed[#printed + 1] = text end -- luacheck: ignore 121
        emit(world, { event = "stats", reports = 12, pushes = 0, polling = true })
        print = realPrint -- luacheck: ignore 121
        contains(printed[1], "pushes=0")
        contains(printed[1], "reports=12")
    end)
end)

describe("DeskLights permissions", function()
    it("explains Input Monitoring once when macOS blocks the mat", function()
        local world, spoon = setup()
        emit(world, { event = "mat", connected = false, error = "not-permitted" })
        emit(world, { event = "mat", connected = false, error = "not-permitted" })
        eq(#world.alerts, 1)
        contains(world.alerts[1], "Input Monitoring")
        eq(spoon:status().mat, false)
    end)
end)
