// DeskLightsHelper: lights a Razer Chroma mouse mat for the DeskLights spoon and keeps
// it in sync with the active layer of a Dygma keyboard.
//
// Hammerspoon starts it with hs.task (so it runs under Hammerspoon's Input Monitoring
// permission) and talks to it in JSON, one object per line. It exits when its stdin
// closes, i.e. when Hammerspoon quits or reloads; the mat keeps its last colors.
//
// stdin (every command carries an increasing "seq"; the spoon re-sends commands until
// they're acknowledged, so the helper skips any seq it has already handled):
//   {"cmd": "start", "poll": 0.03, "fade": 0.08, "layerDelay": 0, "brightness": 1, "keyboard": true, "mat": true,
//    "power": true}
//   {"cmd": "config", ...any of the keys above}
//   {"cmd": "layers", "colors": ["00FEEA", "", ...]}   color per keyboard layer (index 0 = layer 1), "" = unknown
//   {"cmd": "notify", "id": "x", "effect": "pulse" | "flash" | "chase" | "solid", "color": "FF3B30",
//    "period": 1.6, "duration": 10, "count": 3, "priority": 0}   no duration/count = until cleared
//   {"cmd": "clear", "id": "x"}   (no id = every notification)
//   {"cmd": "refresh"}            re-read the keyboard's colors
//   {"cmd": "stats"}              report counters (see "stats" below)
// stdout:
//   {"event": "ready"}
//   {"event": "ack", "seq": Int}       every command up to seq has been handled
//   {"event": "mat", "connected": Bool, "name": String?, "error": "not-permitted" | String?}
//   {"event": "colors", "port": String, "version": String, "palette": [Int], "colormap": [Int], "brightness": Int,
//    "brightnessWireless": Int?, "sides": [Int, Int]?}
//   {"event": "keyboard", "following": "push" | "poll" | null, "secureInput": Bool}   how the layer is followed
//   {"event": "layer", "layer": Int, "from": "push" | "poll" | "read" | "check"}   0-based, on every change
//    ("check": the once-a-second check caught a change the pushes missed)
//   {"event": "pushes", "count": 1}    the first layer packet from the keyboard arrived
//   {"event": "done", "id": String}    a notification with a duration or count has finished
//   {"event": "stats", ...}            counters, in answer to {"cmd": "stats"}
//   {"event": "log", "message": String}
//
// The keyboard is only ever listened to and asked questions (version, palette,
// colormap.map, led.brightnessUG, layer.state); the helper never sends it a command
// that changes a setting or its LEDs.

import Foundation
import IOKit
import IOKit.hid
import IOKit.serial
import Carbon // IsSecureEventInputEnabled

// MARK: - Output

func emit(_ event: String, _ fields: [String: Any] = [:]) {
    var object = fields
    object["event"] = event
    guard JSONSerialization.isValidJSONObject(object),
          var data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else { return }
    data.append(0x0A)
    try? FileHandle.standardOutput.write(contentsOf: data)
}

func log(_ message: String) { emit("log", ["message": message]) }

func now() -> Double { ProcessInfo.processInfo.systemUptime }

// MARK: - Colors

struct RGB: Equatable {
    var r: Double, g: Double, b: Double

    static let black = RGB(r: 0, g: 0, b: 0)

    init(r: Double, g: Double, b: Double) { self.r = r; self.g = g; self.b = b }

    init?(hex: String) {
        var text = hex.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("#") { text.removeFirst() }
        guard text.count == 6, let value = UInt32(text, radix: 16) else { return nil }
        self.init(r: Double((value >> 16) & 0xFF), g: Double((value >> 8) & 0xFF), b: Double(value & 0xFF))
    }

    func mixed(with other: RGB, _ t: Double) -> RGB {
        RGB(r: r + (other.r - r) * t, g: g + (other.g - g) * t, b: b + (other.b - b) * t)
    }

    func scaled(_ k: Double) -> RGB { RGB(r: r * k, g: g * k, b: b * k) }

    var bytes: [UInt8] { [r, g, b].map { UInt8(max(0, min(255, $0.rounded()))) } }
}

// MARK: - Mat (Razer Chroma mouse mats, "extended matrix" protocol)

let kNotPermitted = IOReturn(bitPattern: 0xE000_02E2)

final class Mat {
    static let vendorID = 0x1532
    /// Product ID -> name and LED count (one row of LEDs).
    static let models: [Int: (name: String, leds: Int)] = [0x0C05: ("Razer Strider Chroma", 19)]

    private let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
    private var device: IOHIDDevice?
    private var failing = false
    private(set) var leds = 0
    var onChange: ((Bool) -> Void)?
    var isConnected: Bool { device != nil }

    func start() {
        // The lighting commands go to the mat's mouse interface.
        let matches = Mat.models.keys.map { productID -> [String: Any] in
            [kIOHIDVendorIDKey: Mat.vendorID, kIOHIDProductIDKey: productID,
             kIOHIDPrimaryUsagePageKey: kHIDPage_GenericDesktop, kIOHIDPrimaryUsageKey: kHIDUsage_GD_Mouse]
        }
        IOHIDManagerSetDeviceMatchingMultiple(manager, matches as CFArray)
        let context = Unmanaged.passUnretained(self).toOpaque()
        IOHIDManagerRegisterDeviceMatchingCallback(manager, { context, _, _, device in
            guard let context = context else { return }
            Unmanaged<Mat>.fromOpaque(context).takeUnretainedValue().attach(device)
        }, context)
        IOHIDManagerRegisterDeviceRemovalCallback(manager, { context, _, _, device in
            guard let context = context else { return }
            Unmanaged<Mat>.fromOpaque(context).takeUnretainedValue().detach(device)
        }, context)
        IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
    }

    private func attach(_ candidate: IOHIDDevice) {
        guard device == nil else { return }
        let result = IOHIDDeviceOpen(candidate, IOOptionBits(kIOHIDOptionsTypeNone))
        guard result == kIOReturnSuccess else {
            emit("mat", ["connected": false,
                         "error": result == kNotPermitted ? "not-permitted" : String(format: "could not open the mat (0x%08x)", result)])
            return
        }
        let productID = (IOHIDDeviceGetProperty(candidate, kIOHIDProductIDKey as CFString) as? Int) ?? 0
        let model = Mat.models[productID] ?? (name: "Razer mouse mat", leds: 19)
        device = candidate
        leds = model.leds
        failing = false
        emit("mat", ["connected": true, "name": model.name])
        onChange?(true)
    }

    private func detach(_ gone: IOHIDDevice) {
        guard let current = device, CFEqual(current, gone) else { return }
        device = nil
        emit("mat", ["connected": false])
        onChange?(false)
    }

    /// Show one color per LED (not stored on the mat). False when that didn't work.
    @discardableResult
    func show(_ colors: [RGB]) -> Bool {
        guard let device = device, leds > 0 else { return false }
        var frame: [UInt8] = [0x00, 0x00, 0x00, 0x00, UInt8(leds - 1)] // row 0, columns 0...leds-1
        for color in colors.prefix(leds) { frame += color.bytes }
        let ok = send(device, command: 0x03, size: 0x47, frame)            // set the custom frame
            && send(device, command: 0x02, size: 0x0C, [0x00, 0x00, 0x08])  // show it (custom effect, not stored)
        if !ok && !failing { log("Couldn't update the mat") }
        failing = !ok
        return ok
    }

    /// One 90-byte Razer report: status, transaction ID, remaining packets (2), protocol,
    /// data size, command class, command ID, 80 argument bytes, XOR checksum, reserved.
    private func send(_ device: IOHIDDevice, command: UInt8, size: UInt8, _ arguments: [UInt8]) -> Bool {
        var report = [UInt8](repeating: 0, count: 90)
        report[1] = 0x3F    // transaction ID Razer mouse mats answer to
        report[5] = size
        report[6] = 0x0F    // command class: extended matrix lighting
        report[7] = command
        for (index, byte) in arguments.prefix(80).enumerated() { report[8 + index] = byte }
        report[88] = report[2..<88].reduce(0, ^)
        return IOHIDDeviceSetReport(device, kIOHIDReportTypeFeature, 0, report, report.count) == kIOReturnSuccess
    }
}

// MARK: - Keyboard (Dygma Defy; read-only)
//
// Two channels, neither of which changes anything on the keyboard:
// - Layer pushes: from firmware 2.3.0 the Defy sends a vendor HID report on every
//   layer change (usage page 0xFF00, report ID 5: AA 02 <layer>, the layer its own
//   colors follow). That's how Bazecor's Layer Lens follows layers. We listen to it:
//   it's what makes the mat fast.
// - Focus over the USB serial port: reads the version, palette, colormap, underglow
//   brightness, how the halves are connected and the active layers. Pushes can go
//   missing (macOS withholds keyboard input while Secure Keyboard Entry is on; the
//   keyboard drops them while the Mac's USB sleeps), so `layer.state` is checked once
//   a second, and every pollInterval while pushes can't arrive (Secure Keyboard Entry,
//   or firmware that doesn't push).

final class Keyboard {
    static let vendorID = 0x35EF
    static let TIOCSDTR: UInt = 0x2000_7479 // _IO('t', 121): raise DTR; the firmware only answers once it's up
    static let firstPushVersion = [2, 3, 0]
    static let checkInterval = 1.0

    var pollInterval = 0.03
    /// Poll once a second instead (screens off, mat away): nothing to keep in sync.
    var slow = false {
        didSet { if oldValue != slow && polling { schedulePoll(after: slow ? Keyboard.checkInterval : 0) } }
    }
    var onLayer: ((Int) -> Void)?

    private(set) var enabled = false
    private let hidManager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
    private var hidDevices: [IOHIDDevice] = []
    private var pushSupported = false  // firmware version says so, or a push arrived
    private var notifyPort: IONotificationPortRef?
    private var addedIterator: io_iterator_t = 0
    private var removedIterator: io_iterator_t = 0
    private var ports = Set<String>()
    private var colorsLoaded = false   // read since the keyboard (re)appeared or Bazecor quit
    private var fd: Int32 = -1
    private var path: String?
    private var reader: DispatchSourceRead?
    private var buffer = ""
    private var waiting: ((String?) -> Void)?
    private var queue: [(command: String, handler: (String?) -> Void)] = []
    private var timeout: DispatchWorkItem?
    private var pollWork: DispatchWorkItem?
    private var polling = false
    private var order: [Int] = []      // active layers, most recently activated last
    private var layer = -1
    private var generation = 0         // bumps on every serial (dis)connect so stale callbacks do nothing
    private var lastStatus = ""
    private var pushes = 0             // layer packets received
    private var secureInput = false    // Secure Keyboard Entry: macOS withholds the pushes
    private var pushTrusted = false    // a push arrived and none was missed since
    private var reports = 0            // input reports from the keyboard (all kinds)
    private var checks = 0             // layer.state readings
    private var corrections = 0        // changes the readings caught that pushes missed
    private var reportBuffers: [UnsafeMutablePointer<UInt8>] = []

    private var pushing: Bool { pushSupported && !hidDevices.isEmpty }
    /// Pushes are relied on only once they've been seen to arrive, and not while macOS
    /// withholds them; until then the layer is asked for every pollInterval.
    private var pushesArrive: Bool { pushing && pushTrusted && !secureInput }

    func start() {
        startPushes()
        let port = IONotificationPortCreate(kIOMainPortDefault)
        IONotificationPortSetDispatchQueue(port, .main)
        notifyPort = port
        let context = Unmanaged.passUnretained(self).toOpaque()
        IOServiceAddMatchingNotification(port, kIOFirstMatchNotification, IOServiceMatching(kIOSerialBSDServiceValue), { context, iterator in
            guard let context = context else { return }
            Unmanaged<Keyboard>.fromOpaque(context).takeUnretainedValue().drain(iterator, added: true)
        }, context, &addedIterator)
        IOServiceAddMatchingNotification(port, kIOTerminatedNotification, IOServiceMatching(kIOSerialBSDServiceValue), { context, iterator in
            guard let context = context else { return }
            Unmanaged<Keyboard>.fromOpaque(context).takeUnretainedValue().drain(iterator, added: false)
        }, context, &removedIterator)
        drain(addedIterator, added: true)
        drain(removedIterator, added: false)
        reportStatus()
    }

    /// Off while Bazecor runs: the serial port is all Bazecor's. Pushes keep coming.
    func setEnabled(_ on: Bool) {
        guard on != enabled else { return }
        enabled = on
        if on {
            colorsLoaded = false // Bazecor may have changed them
            connect()
        } else {
            disconnect(reason: "released")
        }
    }

    func refresh() {
        colorsLoaded = false
        if fd >= 0 { loadColors() } else { connect() }
    }

    // MARK: Layer pushes (vendor HID)

    private func startPushes() {
        IOHIDManagerSetDeviceMatching(hidManager, [kIOHIDVendorIDKey: Keyboard.vendorID,
                                                   kIOHIDDeviceUsagePageKey: 0xFF00, kIOHIDDeviceUsageKey: 0x01] as CFDictionary)
        let context = Unmanaged.passUnretained(self).toOpaque()
        IOHIDManagerRegisterDeviceMatchingCallback(hidManager, { context, _, _, device in
            guard let context = context else { return }
            Unmanaged<Keyboard>.fromOpaque(context).takeUnretainedValue().attach(device)
        }, context)
        IOHIDManagerRegisterDeviceRemovalCallback(hidManager, { context, _, _, device in
            guard let context = context else { return }
            Unmanaged<Keyboard>.fromOpaque(context).takeUnretainedValue().detach(device)
        }, context)
        IOHIDManagerScheduleWithRunLoop(hidManager, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
    }

    /// Every input report of the keyboard's interface arrives here (keystrokes too):
    /// anything but a layer packet is dropped on the spot, only counted.
    private func received(_ report: UnsafeMutablePointer<UInt8>, _ length: Int) {
        reports += 1
        guard length >= 32 else { return }
        let bytes = UnsafeBufferPointer(start: report, count: length)
        let base = bytes[0] == 0xAA ? 0 : (bytes[1] == 0xAA ? 1 : -1)
        guard base >= 0, bytes[base + 1] == 0x02 else { return }
        pushed(Int(bytes[base + 2]))
    }

    private func attach(_ device: IOHIDDevice) {
        guard !hidDevices.contains(where: { CFEqual($0, device) }) else { return }
        let result = IOHIDDeviceOpen(device, IOOptionBits(kIOHIDOptionsTypeNone)) // shared: never seizes the keyboard
        guard result == kIOReturnSuccess else {
            log(String(format: "Couldn't listen for layer changes (0x%08x)", result))
            return
        }
        // Listen on the device itself: the manager only forwards reports from devices it
        // opened, and it never opens any here.
        let size = max(64, (IOHIDDeviceGetProperty(device, kIOHIDMaxInputReportSizeKey as CFString) as? Int) ?? 64)
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: size)
        IOHIDDeviceRegisterInputReportCallback(device, buffer, size, { context, _, _, _, _, report, length in
            guard let context = context else { return }
            Unmanaged<Keyboard>.fromOpaque(context).takeUnretainedValue().received(report, length)
        }, Unmanaged.passUnretained(self).toOpaque())
        hidDevices.append(device)
        reportBuffers.append(buffer) // a handful at most (one per (re)plug): kept for the helper's life
        reportStatus()
    }

    private func detach(_ device: IOHIDDevice) {
        hidDevices.removeAll { CFEqual($0, device) }
        reportStatus()
    }

    private func pushed(_ value: Int) {
        pushSupported = true
        pushes += 1
        if pushes == 1 { emit("pushes", ["count": 1]) }
        if !pushTrusted {
            pushTrusted = true // they do arrive: checking once a second is enough from now on
            reportStatus()
        }
        setLayer(value, from: "push")
    }

    /// {"event": "stats", ...}: what has arrived so far, for diagnosing.
    func stats() {
        emit("stats", ["reports": reports, "pushes": pushes, "checks": checks, "corrections": corrections,
                       "devices": hidDevices.count, "pushSupported": pushSupported, "pushTrusted": pushTrusted,
                       "secureInput": secureInput, "polling": polling, "portOpen": fd >= 0, "layer": layer])
    }

    // MARK: Focus over serial

    private func drain(_ iterator: io_iterator_t, added: Bool) {
        var service = IOIteratorNext(iterator)
        while service != 0 {
            let callout = IORegistryEntryCreateCFProperty(service, kIOCalloutDeviceKey as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? String
            if let callout = callout {
                if added {
                    let vendor = IORegistryEntrySearchCFProperty(service, kIOServicePlane, "idVendor" as CFString, kCFAllocatorDefault,
                                                                 IOOptionBits(kIORegistryIterateRecursively | kIORegistryIterateParents)) as? Int
                    if vendor == Keyboard.vendorID, ports.insert(callout).inserted { colorsLoaded = false }
                } else if ports.remove(callout) != nil, callout == path {
                    disconnect(reason: "unplugged")
                }
            }
            IOObjectRelease(service)
            service = IOIteratorNext(iterator)
        }
        if added { connect() }
    }

    private func connect() {
        guard enabled, fd < 0, let candidate = ports.sorted().first else { return }
        let handle = Darwin.open(candidate, O_RDWR | O_NOCTTY | O_NONBLOCK)
        guard handle >= 0 else {
            log("Couldn't open \(candidate): \(String(cString: strerror(errno)))")
            return
        }
        var settings = termios()
        tcgetattr(handle, &settings)
        cfmakeraw(&settings)
        settings.c_cflag |= tcflag_t(CLOCAL | CREAD)
        cfsetspeed(&settings, speed_t(B115200)) // never 1200 baud: that reboots many boards into their bootloader
        tcsetattr(handle, TCSANOW, &settings)
        _ = ioctl(handle, Keyboard.TIOCSDTR)
        tcflush(handle, TCIOFLUSH)

        fd = handle
        path = candidate
        buffer = ""
        order = []
        generation += 1
        let source = DispatchSource.makeReadSource(fileDescriptor: handle, queue: .main)
        source.setEventHandler { [weak self] in self?.readAvailable() }
        source.setCancelHandler { Darwin.close(handle) }
        source.resume()
        reader = source
        if colorsLoaded { startPolling() } else { loadColors() }
    }

    private func disconnect(reason: String) {
        guard fd >= 0 else { return }
        generation += 1
        reader?.cancel() // closes the port
        reader = nil
        fd = -1
        path = nil
        buffer = ""
        waiting = nil
        queue = []
        polling = false
        timeout?.cancel()
        pollWork?.cancel()
        if !["released", "unplugged", "idle"].contains(reason) {
            log("Keyboard port closed: \(reason)")
            // Still plugged in? Try again shortly (an unplug removes the port first).
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.connect() }
        }
        reportStatus()
    }

    private func readAvailable() {
        var chunk = [UInt8](repeating: 0, count: 4096)
        let count = Darwin.read(fd, &chunk, chunk.count)
        if count > 0 {
            buffer += String(decoding: chunk[0..<count], as: UTF8.self)
            processBuffer()
        } else if count == 0 || (errno != EAGAIN && errno != EINTR) {
            disconnect(reason: "read failed")
        }
    }

    /// A Focus reply ends with a line holding a single ".".
    private func processBuffer() {
        let text = buffer.replacingOccurrences(of: "\r", with: "")
        let end: Range<String.Index>?
        if text.hasPrefix(".\n") { end = text.range(of: ".\n") } else { end = text.range(of: "\n.\n") }
        guard let end = end else { buffer = text; return }
        let reply = String(text[text.startIndex..<end.lowerBound])
        buffer = String(text[end.upperBound...])
        finish(reply)
    }

    private func ask(_ command: String, _ handler: @escaping (String?) -> Void) {
        queue.append((command, handler))
        sendNext()
    }

    private func sendNext() {
        guard waiting == nil, fd >= 0, !queue.isEmpty else { return }
        let (command, handler) = queue.removeFirst()
        waiting = handler
        let bytes = Array((command + "\n").utf8)
        guard Darwin.write(fd, bytes, bytes.count) == bytes.count else {
            disconnect(reason: "write failed")
            return
        }
        let current = generation
        let work = DispatchWorkItem { [weak self] in
            guard let self = self, self.generation == current, self.waiting != nil else { return }
            self.buffer = ""
            self.finish(nil) // no answer in time
        }
        timeout = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: work)
    }

    private func finish(_ reply: String?) {
        timeout?.cancel()
        timeout = nil
        let handler = waiting
        waiting = nil
        handler?(reply)
        sendNext()
    }

    static func numbers(_ reply: String?) -> [Int] {
        (reply ?? "").split(whereSeparator: { $0 == " " || $0 == "\n" }).compactMap { Int($0) }
    }

    /// "v2.6.0" -> at least 2.3.0?
    static func pushes(_ version: String) -> Bool {
        let parts = version.trimmingCharacters(in: CharacterSet(charactersIn: "v \n"))
            .split(separator: ".").map { Int($0.prefix { $0.isNumber }) ?? 0 }
        for (index, minimum) in firstPushVersion.enumerated() {
            let part = index < parts.count ? parts[index] : 0
            if part != minimum { return part > minimum }
        }
        return true
    }

    private func loadColors() {
        let current = generation
        var colors: [String: Any] = ["port": path ?? ""]
        ask("version") { [weak self] reply in
            let version = reply?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            colors["version"] = version
            if Keyboard.pushes(version) { self?.pushSupported = true }
        }
        ask("palette") { reply in colors["palette"] = Keyboard.numbers(reply) }
        ask("colormap.map") { reply in colors["colormap"] = Keyboard.numbers(reply) }
        ask("led.brightnessUG") { reply in colors["brightness"] = Keyboard.numbers(reply).first ?? 255 }
        ask("led.brightnessUG.wireless") { reply in
            if let value = Keyboard.numbers(reply).first { colors["brightnessWireless"] = value }
        }
        // How each half is connected (1/2 cable, 3/4 radio, 9/10 Bluetooth, 0 unknown): the
        // keyboard uses the cabled brightness only when both halves are on the cable.
        var left: Int?
        ask("hardware.sideLeft") { reply in left = Keyboard.numbers(reply).first }
        ask("hardware.sideRight") { reply in
            if let left = left, let right = Keyboard.numbers(reply).first { colors["sides"] = [left, right] }
        }
        let pushesBefore = pushes
        ask("layer.state") { [weak self] reply in
            guard let self = self, self.generation == current else { return }
            emit("colors", colors)
            self.colorsLoaded = true
            if let reply = reply { self.update(Keyboard.numbers(reply), pushesBefore: pushesBefore) }
            self.startPolling()
        }
    }

    private func startPolling() {
        polling = true
        reportStatus()
        schedulePoll(after: nextCheck)
    }

    /// Once a second while pushes arrive (just catching misses), pollInterval when
    /// they can't, once a second whatever the case while nothing needs to be in sync.
    private var nextCheck: Double { slow || pushesArrive ? Keyboard.checkInterval : pollInterval }

    private func schedulePoll(after delay: Double) {
        pollWork?.cancel()
        let current = generation
        let work = DispatchWorkItem { [weak self] in
            guard let self = self, self.generation == current else { return }
            let secure = IsSecureEventInputEnabled()
            if secure != self.secureInput {
                self.secureInput = secure
                self.reportStatus()
            }
            let pushesBefore = self.pushes
            self.checks += 1
            self.ask("layer.state") { [weak self] reply in
                guard let self = self, self.generation == current else { return }
                if let reply = reply { self.update(Keyboard.numbers(reply), pushesBefore: pushesBefore) }
                self.schedulePoll(after: reply == nil ? 1 : self.nextCheck)
            }
        }
        pollWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// `layer.state` lists every layer as 0/1. Like the keyboard's colors, follow the
    /// most recently activated one (a held layer key over a locked layer, for example).
    /// While pushes arrive they are the authority (they name exactly that layer); the
    /// list only corrects a missed one: the shown layer isn't active at all. A reading
    /// that raced a push (one arrived while it was asked) is ignored.
    private func update(_ bits: [Int], pushesBefore: Int) {
        guard !bits.isEmpty, bits.allSatisfy({ $0 == 0 || $0 == 1 }) else { return }
        let active = bits.indices.filter { bits[$0] == 1 }
        order.removeAll { !active.contains($0) }
        for index in active where !order.contains(index) { order.append(index) }
        let top = order.last ?? 0
        if layer < 0 || !pushesArrive {
            setLayer(top, from: layer < 0 ? "read" : "poll")
        } else if pushes == pushesBefore, !active.contains(layer) {
            corrections += 1
            pushTrusted = false // a push went missing: ask every pollInterval until they arrive again
            reportStatus()
            setLayer(top, from: "check")
        }
    }

    private func setLayer(_ value: Int, from source: String) {
        if source == "push" { // keep the activation order in step for later checks
            order.removeAll { $0 == value }
            order.append(value)
        }
        guard value != layer else { return }
        layer = value
        onLayer?(value)
        emit("layer", ["layer": value, "from": source])
    }

    /// {"event": "keyboard", "following": "push" | "poll" | null, "secureInput": Bool}, on change.
    private func reportStatus() {
        let following = pushesArrive && polling ? "push" : (polling ? "poll" : "")
        let status = following + (secureInput ? "+secure" : "")
        guard status != lastStatus else { return }
        lastStatus = status
        emit("keyboard", ["following": following.isEmpty ? NSNull() : following, "secureInput": secureInput])
    }
}

// MARK: - Lights (what the mat shows)

struct Notice {
    let id: String
    let effect: String
    let color: RGB
    let period: Double
    let priority: Int
    let sequence: Int
    let start: Double
    let ends: Double?

    var animated: Bool { effect != "solid" && period > 0 }

    func frame(at time: Double, base: RGB?, leds: Int) -> [RGB] {
        let phase = period > 0 ? (time - start).truncatingRemainder(dividingBy: period) / period : 0
        switch effect {
        case "pulse": // starts bright, breathes down to a glow and back
            let level = 0.12 + 0.88 * (0.5 + 0.5 * cos(2 * Double.pi * phase))
            return Array(repeating: color.scaled(level), count: leds)
        case "flash":
            return Array(repeating: phase < 0.5 ? color : .black, count: leds)
        case "chase": // a comet running around the mat over a dimmed layer color
            let background = (base ?? .black).scaled(0.15)
            let head = phase * Double(leds)
            let tail = max(3, Double(leds) / 4)
            return (0..<leds).map { index in
                var distance = head - Double(index)
                if distance < 0 { distance += Double(leds) }
                let k = distance < tail ? pow(1 - distance / tail, 2) : 0
                return background.mixed(with: color, k)
            }
        default:
            return Array(repeating: color, count: leds)
        }
    }
}

final class Lights {
    let mat: Mat
    var fade = 0.08
    var brightness = 1.0 { didSet { lastSent = nil; render() } }
    private(set) var power = true
    private(set) var enabled = true
    private var layerColors: [RGB?] = []
    private var layer = -1
    private var notices: [String: Notice] = [:]
    private var sequence = 0
    private var shown: [RGB]?
    private var fadeFrom: [RGB]?
    private var fadeStart = 0.0
    private var lastSent: [UInt8]?
    private var timer: DispatchSourceTimer?

    init(mat: Mat) { self.mat = mat }

    private var base: RGB? { layer >= 0 && layer < layerColors.count ? layerColors[layer] : nil }

    private var topNotice: Notice? {
        notices.values.max { ($0.priority, $0.sequence) < ($1.priority, $1.sequence) }
    }

    func setLayer(_ value: Int) { if value != layer { layer = value; changed() } }
    func setLayerColors(_ colors: [RGB?]) { layerColors = colors; changed() }
    func setPower(_ on: Bool) { if on != power { power = on; changed() } }

    func setEnabled(_ on: Bool) {
        guard on != enabled else { return }
        enabled = on
        lastSent = nil
        shown = nil
        fadeFrom = nil
        render()
    }

    func matChanged() {
        lastSent = nil
        shown = nil
        fadeFrom = nil
        render()
    }

    func notify(id: String, effect: String, color: RGB, period: Double, duration: Double?, count: Int?, priority: Int) {
        sequence += 1
        let start = now()
        var ends: Double?
        if let duration = duration, duration > 0 { ends = start + duration }
        else if let count = count, count > 0, period > 0 { ends = start + Double(count) * period }
        notices[id] = Notice(id: id, effect: effect, color: color, period: period, priority: priority,
                             sequence: sequence, start: start, ends: ends)
        if let ends = ends {
            DispatchQueue.main.asyncAfter(deadline: .now() + (ends - start) + 0.01) { [weak self] in self?.render() }
        }
        changed()
    }

    func clear(_ id: String?) {
        if let id = id { notices[id] = nil } else { notices = [:] }
        changed()
    }

    /// Something to show changed: fade from what the mat shows now.
    private func changed() {
        fadeFrom = shown
        fadeStart = now()
        render()
    }

    func render() {
        let time = now()
        for (id, notice) in notices where notice.ends.map({ time >= $0 }) ?? false {
            notices[id] = nil
            emit("done", ["id": id])
            fadeFrom = shown
            fadeStart = time
        }
        guard enabled, mat.isConnected else { stopTimer(); return }

        let leds = mat.leds
        let notice = power ? topNotice : nil
        var frame: [RGB]
        if !power { frame = Array(repeating: .black, count: leds) }
        else if let notice = notice { frame = notice.frame(at: time, base: base, leds: leds) }
        else if let base = base { frame = Array(repeating: base, count: leds) }
        else { stopTimer(); return } // nothing to show yet: leave the mat as it is

        var fading = false
        if let from = fadeFrom, from.count == leds, fade > 0, time - fadeStart < fade {
            let t = (time - fadeStart) / fade
            let eased = t * t * (3 - 2 * t)
            frame = zip(from, frame).map { $0.mixed(with: $1, eased) }
            fading = true
        } else {
            fadeFrom = nil
        }
        shown = frame

        let output = frame.map { $0.scaled(brightness) }
        let bytes = output.flatMap { $0.bytes }
        if bytes != lastSent, mat.show(output) { lastSent = bytes }

        let animating = fading || (notice.map { $0.animated || $0.ends != nil } ?? false)
        if animating { startTimer() } else { stopTimer() }
    }

    private func startTimer() {
        guard timer == nil else { return }
        let source = DispatchSource.makeTimerSource(queue: .main)
        source.schedule(deadline: .now() + 1.0 / 60, repeating: 1.0 / 60, leeway: .milliseconds(2))
        source.setEventHandler { [weak self] in self?.render() }
        source.resume()
        timer = source
    }

    private func stopTimer() {
        timer?.cancel()
        timer = nil
    }
}

// MARK: - Commands

let mat = Mat()
let lights = Lights(mat: mat)
let keyboard = Keyboard()
var started = false
var layerDelay = 0.0 // hold layer changes this long, to land with the keyboard's own LEDs
var lastSeq = 0

func updatePollSpeed() { keyboard.slow = !(lights.power && lights.enabled && mat.isConnected) }

mat.onChange = { _ in
    lights.matChanged()
    updatePollSpeed()
}
keyboard.onLayer = { layer in
    if layerDelay > 0 {
        DispatchQueue.main.asyncAfter(deadline: .now() + layerDelay) { lights.setLayer(layer) }
    } else {
        lights.setLayer(layer)
    }
}

func number(_ value: Any?) -> Double? { (value as? NSNumber)?.doubleValue }

func handle(_ line: String) {
    guard let data = line.data(using: .utf8),
          let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
          let command = object["cmd"] as? String else {
        log("Ignoring a malformed command")
        return
    }
    if let seq = number(object["seq"]).map({ Int($0) }) {
        guard seq > lastSeq else { return } // already handled (re-sent before our ack arrived)
        lastSeq = seq
    }
    switch command {
    case "start", "config":
        if let poll = number(object["poll"]) { keyboard.pollInterval = max(0.01, poll) }
        if let fade = number(object["fade"]) { lights.fade = max(0, fade) }
        if let delay = number(object["layerDelay"]) { layerDelay = min(2, max(0, delay)) }
        if let brightness = number(object["brightness"]) { lights.brightness = min(1, max(0, brightness)) }
        if let power = object["power"] as? Bool {
            let woke = power && !lights.power
            lights.setPower(power)
            // The keyboard dropped any layer change made while the Mac slept, and its
            // halves may have been (un)plugged: read everything again.
            if woke && started { keyboard.refresh() }
        }
        if let on = object["mat"] as? Bool { lights.setEnabled(on) }
        if let on = object["keyboard"] as? Bool { keyboard.setEnabled(on) }
        if command == "start" && !started {
            started = true
            if object["keyboard"] == nil { keyboard.setEnabled(true) }
            mat.start()
            keyboard.start()
        }
        updatePollSpeed()
    case "layers":
        let colors = (object["colors"] as? [Any]) ?? []
        lights.setLayerColors(colors.map { ($0 as? String).flatMap { RGB(hex: $0) } })
    case "notify":
        guard let id = object["id"] as? String, let color = (object["color"] as? String).flatMap({ RGB(hex: $0) }) else {
            log("notify needs an id and a color")
            return
        }
        lights.notify(id: id, effect: object["effect"] as? String ?? "pulse", color: color,
                      period: number(object["period"]) ?? 1.6, duration: number(object["duration"]),
                      count: number(object["count"]).map { Int($0) }, priority: number(object["priority"]).map { Int($0) } ?? 0)
    case "clear":
        lights.clear(object["id"] as? String)
    case "refresh":
        keyboard.refresh()
    case "stats":
        keyboard.stats()
    default:
        log("Unknown command: \(command)")
    }
}

var pending = ""
FileHandle.standardInput.readabilityHandler = { input in
    let data = input.availableData
    DispatchQueue.main.async {
        if data.isEmpty { exit(0) } // Hammerspoon closed our stdin: it quit or reloaded
        pending += String(decoding: data, as: UTF8.self)
        while let newline = pending.firstIndex(of: "\n") {
            let line = String(pending[..<newline])
            pending.removeSubrange(...newline)
            if !line.trimmingCharacters(in: .whitespaces).isEmpty { handle(line) }
        }
        if lastSeq > 0 { emit("ack", ["seq": lastSeq]) }
    }
}

emit("ready")
CFRunLoopRun()
