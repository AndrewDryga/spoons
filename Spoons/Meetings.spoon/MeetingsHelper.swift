// MeetingsHelper: reads macOS Calendar (EventKit) for the Meetings spoon.
//
// Hammerspoon can't read calendars itself (its Info.plist has no calendar usage
// description), so the spoon builds this tiny app on first use and launches it
// with `open`. As its own app it gets its own "allow calendar access" prompt.
//
// Usage: MeetingsHelper --from <epoch> --to <epoch> --out <path>
// Writes one JSON document to <path> and exits:
//   { "status": "ok" | "denied" | "restricted" | "pending" | "error",
//     "message": String?, "uses24h": Bool, "generatedAt": Number,
//     "calendars": [ { id, title, source, color } ],
//     "events": [ { id, title, start, end, allDay, calendarId, location, url, notes,
//                   attendees, myStatus, status, availability, organizer,
//                   attachments: [ { url, title } ] } ] }

import EventKit
import Foundation
import ObjectiveC

func argument(_ name: String) -> String? {
    let args = CommandLine.arguments
    guard let index = args.firstIndex(of: name), index + 1 < args.count else { return nil }
    return args[index + 1]
}

let outPath = argument("--out")
let from = Date(timeIntervalSince1970: Double(argument("--from") ?? "") ?? Date().timeIntervalSince1970 - 43_200)
let to = Date(timeIntervalSince1970: Double(argument("--to") ?? "") ?? Date().timeIntervalSince1970 + 129_600)

// Whether the user's locale shows 24-hour time ("HH:mm" rather than "h:mm a").
let uses24h: Bool = {
    let format = DateFormatter.dateFormat(fromTemplate: "j", options: 0, locale: Locale.current) ?? ""
    return !format.contains("a")
}()

func finish(_ payload: [String: Any]) -> Never {
    var document = payload
    document["uses24h"] = uses24h
    document["generatedAt"] = Date().timeIntervalSince1970
    if let outPath = outPath,
       let data = try? JSONSerialization.data(withJSONObject: document, options: [.sortedKeys]) {
        try? data.write(to: URL(fileURLWithPath: outPath), options: .atomic)
    }
    exit(0)
}

func hex(_ color: CGColor?) -> String? {
    guard let color = color,
          let srgb = CGColorSpace(name: CGColorSpace.sRGB),
          let converted = color.converted(to: srgb, intent: .defaultIntent, options: nil),
          let c = converted.components, c.count >= 3 else { return nil }
    return String(format: "#%02X%02X%02X", Int(c[0] * 255), Int(c[1] * 255), Int(c[2] * 255))
}

func participantStatus(_ status: EKParticipantStatus) -> String {
    switch status {
    case .accepted: return "accepted"
    case .declined: return "declined"
    case .tentative: return "tentative"
    case .pending: return "pending"
    case .delegated: return "delegated"
    case .completed: return "completed"
    case .inProcess: return "inProcess"
    default: return "unknown"
    }
}

func eventStatus(_ status: EKEventStatus) -> String {
    switch status {
    case .confirmed: return "confirmed"
    case .tentative: return "tentative"
    case .canceled: return "canceled"
    default: return "none"
    }
}

func availability(_ value: EKEventAvailability) -> String {
    switch value {
    case .busy: return "busy"
    case .free: return "free"
    case .tentative: return "tentative"
    case .unavailable: return "unavailable"
    default: return "notSupported"
    }
}

// Attachments (e.g. a Google Drive sheet attached in Google Calendar). EventKit has
// no public API for them, so look for a private `attachments` collection and read
// only NSString/NSURL-typed properties of each item (plain getters, safe to call):
// the first http(s) value is the link, a file-name/title property the name.
func attachments(of item: EKCalendarItem) -> [[String: String]] {
    let object = item as NSObject
    guard object.responds(to: NSSelectorFromString("attachments")),
          let raw = object.value(forKey: "attachments") else { return [] }
    var items: [AnyObject] = []
    if let set = raw as? NSSet { items = set.allObjects as [AnyObject] }
    else if let array = raw as? NSArray { items = array as [AnyObject] }

    var out: [[String: String]] = []
    for case let attachment as NSObject in items {
        var link: String?
        var name: String?
        var cls: AnyClass? = object_getClass(attachment)
        while let current = cls, current != NSObject.self {
            var count: UInt32 = 0
            if let properties = class_copyPropertyList(current, &count) {
                for i in 0..<Int(count) {
                    let property = properties[i]
                    let key = String(cString: property_getName(property))
                    let type = property_getAttributes(property).map { String(cString: $0) } ?? ""
                    let isString = type.hasPrefix("T@\"NSString\"")
                    let isURL = type.hasPrefix("T@\"NSURL\"")
                    guard isString || isURL, attachment.responds(to: NSSelectorFromString(key)) else { continue }
                    let value = attachment.value(forKey: key)
                    let text = (value as? URL)?.absoluteString ?? (value as? String)
                    guard let text = text, !text.isEmpty else { continue }
                    if text.hasPrefix("http://") || text.hasPrefix("https://") {
                        if link == nil { link = text }
                    } else if name == nil, ["filename", "title", "displayname", "name"].contains(key.lowercased()) {
                        name = text
                    }
                }
                free(properties)
            }
            cls = class_getSuperclass(current)
        }
        if let link = link { out.append(["url": link, "title": name ?? ""]) }
    }
    return out
}

let store = EKEventStore()

func fetchAndFinish() -> Never {
    var calendars: [[String: Any]] = []
    for calendar in store.calendars(for: .event) {
        var entry: [String: Any] = ["id": calendar.calendarIdentifier, "title": calendar.title,
                                    "source": calendar.source?.title ?? ""]
        if let color = hex(calendar.cgColor) { entry["color"] = color }
        calendars.append(entry)
    }

    let predicate = store.predicateForEvents(withStart: from, end: to, calendars: nil)
    var events: [[String: Any]] = []
    for event in store.events(matching: predicate) {
        let start = event.startDate.timeIntervalSince1970
        var myStatus = "none"
        if let me = event.attendees?.first(where: { $0.isCurrentUser }) {
            myStatus = participantStatus(me.participantStatus)
        } else if event.organizer?.isCurrentUser == true {
            myStatus = "organizer"
        }
        var entry: [String: Any] = [
            // occurrences of a recurring event share eventIdentifier: add the start
            "id": "\(event.eventIdentifier ?? event.calendarItemIdentifier)@\(Int(start))",
            "title": event.title ?? "",
            "start": start,
            "end": event.endDate.timeIntervalSince1970,
            "allDay": event.isAllDay,
            "calendarId": event.calendar.calendarIdentifier,
            "attendees": event.attendees?.count ?? 0,
            "myStatus": myStatus,
            "status": eventStatus(event.status),
            "availability": availability(event.availability),
        ]
        if let location = event.location, !location.isEmpty { entry["location"] = location }
        if let url = event.url?.absoluteString { entry["url"] = url }
        if let notes = event.notes, !notes.isEmpty { entry["notes"] = String(notes.prefix(6000)) }
        if let organizer = event.organizer?.name { entry["organizer"] = organizer }
        let files = attachments(of: event)
        if !files.isEmpty { entry["attachments"] = files }
        events.append(entry)
    }
    finish(["status": "ok", "calendars": calendars, "events": events])
}

func authorized(_ status: EKAuthorizationStatus) -> Bool {
    if #available(macOS 14.0, *) { return status == .fullAccess }
    return status == .authorized
}

let status = EKEventStore.authorizationStatus(for: .event)
if authorized(status) { fetchAndFinish() }

switch status {
case .denied:
    finish(["status": "denied", "message": "Calendar access is off for Hammerspoon Meetings"])
case .restricted:
    finish(["status": "restricted", "message": "Calendar access is restricted on this Mac"])
case .notDetermined:
    let done = DispatchSemaphore(value: 0)
    var granted = false
    let completion: (Bool, Error?) -> Void = { ok, _ in granted = ok; done.signal() }
    if #available(macOS 14.0, *) {
        store.requestFullAccessToEvents(completion: completion)
    } else {
        store.requestAccess(to: .event, completion: completion)
    }
    if done.wait(timeout: .now() + 300) == .timedOut {
        finish(["status": "pending", "message": "Waiting for calendar access to be allowed"])
    }
    if granted { fetchAndFinish() }
    finish(["status": "denied", "message": "Calendar access was not allowed"])
default:
    // e.g. write-only access (macOS 14+): we need to read events
    finish(["status": "denied", "message": "Hammerspoon Meetings needs full calendar access"])
}
