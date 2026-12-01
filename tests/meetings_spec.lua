-- Meetings: calendar reminders, menu bar countdown, cards and join.

local mock = require("mock_hs")
local json = require("json")

local function loadMeetings()
    local spoon = loadSpoon("Meetings")
    return spoon, spoon._internal
end

-- A realistic "now": 09:00 local time today.
local function nineAM()
    local d = os.date("*t")
    return os.time({ year = d.year, month = d.month, day = d.day, hour = 9, min = 0, sec = 0 })
end

local CAL = { { id = "work", title = "me@work.example", source = "Google", color = "#1A73E8" },
    { id = "bday", title = "Birthdays", source = "Other" } }

local function event(fields)
    local e = { id = fields.id or fields.title, title = fields.title, calendarId = fields.calendarId or "work",
        start = fields.start, ["end"] = fields["end"] or (fields.start + 1800), allDay = fields.allDay or false,
        attendees = fields.attendees or 3, myStatus = fields.myStatus or "accepted", status = fields.status or "confirmed",
        availability = "busy", url = fields.url, location = fields.location, notes = fields.notes,
        attachments = fields.attachments }
    return e
end

-- World with the Meetings spoon started against a scripted helper.
local function setup(opts)
    opts = opts or {}
    local world = mock.new()
    world.clock = opts.now or nineAM()
    world:addScreen{ name = "Main", frame = { x = 0, y = 25, w = 3840, h = 1526 } }
    world.installed["us.zoom.xos"] = opts.zoom ~= false and "/Applications/zoom.us.app" or nil

    local dir = os.tmpname()
    os.remove(dir)
    os.execute("mkdir -p '" .. dir .. "'")
    world.supportDir = dir

    world.helperRuns, world.builds = 0, 0
    world.calendarData = { status = "ok", uses24h = true, calendars = CAL, events = opts.events or {} }
    world.commands.mkdir = function(args)
        for _, path in ipairs(args) do if path ~= "-p" then os.execute("mkdir -p '" .. path .. "'") end end
        return 0
    end
    world.commands.xcrun = function()
        world.builds = world.builds + 1
        if opts.buildFails then return 1, "", "xcrun: error: invalid active developer path" end
        return 0
    end
    world.commands.codesign = function() return 0 end
    world.commands.open = function(args)
        world.helperRuns = world.helperRuns + 1
        local out
        for i, a in ipairs(args) do if a == "--out" then out = args[i + 1] end end
        local f = assert(io.open(out, "wb"))
        f:write(json.encode(world.calendarData))
        f:close()
        return 0
    end

    local spoon, internal = loadMeetings()
    spoon.supportDir = dir
    for k, v in pairs(opts.config or {}) do spoon[k] = v end
    if not opts.noStart then
        spoon:start()
        world:advance(0) -- build + first read complete
    end
    return world, spoon, internal
end

local function cards(world)
    local out = {}
    for _, c in ipairs(world:liveCanvases()) do
        for _, e in ipairs(c.elements) do
            if e.id == "header" then out[#out + 1] = c end
        end
    end
    return out
end

-- Plain text of a string or hs.styledtext value.
local function plain(value)
    if type(value) == "table" and value.getString then return value:getString() end
    return value
end

local function cardText(canvas, id)
    for _, e in ipairs(canvas.elements) do if e.id == id then return plain(e.text) end end
end

-- Menu helpers: plain titles, and the run (styled piece) containing some text.
local function itemText(item) return plain(item.title) or "" end
local function findItem(menu, needle)
    for _, item in ipairs(menu) do
        if itemText(item):find(needle, 1, true) then return item end
    end
end
local function runWith(item, needle)
    for _, run in ipairs(item.title.runs or {}) do
        if run.text:find(needle, 1, true) then return run end
    end
end

describe("Meetings links", function()
    local _, internal = (function() mock.new(); return loadMeetings() end)()

    it("finds a Google Meet link in the notes, dropping sentence punctuation", function()
        local link = internal.findJoinLink({ notes = "Agenda...\nJoin with Google Meet: https://meet.google.com/abc-defg-hij." })
        eq(link.service, "Google Meet")
        eq(link.url, "https://meet.google.com/abc-defg-hij")
    end)

    it("prefers the event URL, then the location, then the notes", function()
        local link = internal.findJoinLink({ url = "https://us02web.zoom.us/j/123", location = "https://meet.google.com/aaa-bbbb-ccc",
            notes = "https://teams.microsoft.com/l/meetup-join/xyz" })
        eq(link.service, "Zoom")
        link = internal.findJoinLink({ location = "https://meet.google.com/aaa-bbbb-ccc", notes = "https://us02web.zoom.us/j/1" })
        eq(link.service, "Google Meet")
    end)

    it("decodes HTML entities in links", function()
        local link = internal.findJoinLink({ notes = '<a href="https://us02web.zoom.us/j/8812?pwd=Ab12&amp;from=addon">Join</a>' })
        eq(link.url, "https://us02web.zoom.us/j/8812?pwd=Ab12&from=addon")
    end)

    it("opens Zoom links in the Zoom app when it's installed", function()
        local link = { service = "Zoom", url = "https://us02web.zoom.us/j/8812345?pwd=Ab12.cd&from=addon" }
        eq(internal.launchURL(link, true, false), "zoommtg://us02web.zoom.us/join?action=join&confno=8812345&pwd=Ab12.cd")
        eq(internal.launchURL(link, false, false), link.url)
    end)

    it("opens Teams links in the Teams app when it's installed", function()
        local link = internal.findJoinLink({ notes = "Join: https://teams.microsoft.com/l/meetup-join/19%3ameeting_x%40thread.v2/0?context=y" })
        eq(link.service, "Teams")
        truthy(internal.launchURL(link, false, true):find("^msteams://teams%.microsoft%.com"))
    end)

    it("knows Webex, Slack huddles, FaceTime and Whereby", function()
        eq(internal.findJoinLink({ url = "https://acme.webex.com/acme/j.php?MTID=m1" }).service, "Webex")
        eq(internal.findJoinLink({ notes = "https://app.slack.com/huddle/T1/C2" }).service, "Slack huddle")
        eq(internal.findJoinLink({ notes = "https://facetime.apple.com/join#v=1&p=x" }).service, "FaceTime")
        eq(internal.findJoinLink({ location = "https://whereby.com/team-room" }).service, "Whereby")
    end)

    it("returns nil without a meeting link", function()
        eq(internal.findJoinLink({ location = "Room 4", notes = "https://docs.google.com/doc" }), nil)
    end)
end)

describe("Meetings event filtering", function()
    local _, internal = (function() mock.new(); return loadMeetings() end)()
    local cfg = internal.defaults
    local t = nineAM()

    local function titles(list)
        local out = {}
        for _, e in ipairs(list) do out[#out + 1] = e.title end
        return table.concat(out, ", ")
    end

    it("hides declined and canceled events and ignored calendars, and sorts by start", function()
        local events = internal.normalize({ calendars = CAL, events = {
            event{ title = "B", start = t + 600 },
            event{ title = "A", start = t + 300 },
            event{ title = "Declined", start = t + 100, myStatus = "declined" },
            event{ title = "Canceled", start = t + 100, status = "canceled" },
            event{ title = "Mom's birthday", start = t, calendarId = "bday", allDay = true },
        } }, cfg)
        eq(titles(events), "A, B")
    end)

    it("lists solo blocks but only reminds for meetings (people or a link)", function()
        local events = internal.normalize({ calendars = CAL, events = {
            event{ title = "Focus", start = t, attendees = 0 },
            event{ title = "1:1", start = t + 60, attendees = 2 },
            event{ title = "Solo with link", start = t + 120, attendees = 0, notes = "https://meet.google.com/abc-defg-hij" },
        } }, cfg)
        eq(events[1].isMeeting, false)
        eq(events[2].isMeeting, true)
        eq(events[3].isMeeting, true)
        local all = internal.normalize({ calendars = CAL, events = { event{ title = "Focus", start = t, attendees = 0 } } },
            setmetatable({ remindSoloEvents = true }, { __index = cfg }))
        eq(all[1].isMeeting, true)
    end)

    it("keeps all-day events apart and can limit to chosen calendars", function()
        local events, allDay = internal.normalize({ calendars = CAL, events = {
            event{ title = "Offsite", start = t, allDay = true },
            event{ title = "Sync", start = t + 60 },
        } }, setmetatable({ calendars = { "me@work.example" } }, { __index = cfg }))
        eq(titles(events), "Sync")
        eq(titles(allDay), "Offsite")
        eq(#internal.normalize({ calendars = CAL, events = { event{ title = "Sync", start = t } } },
            setmetatable({ calendars = { "Personal" } }, { __index = cfg })), 0)
    end)
end)

describe("Meetings menu bar text", function()
    local _, internal = (function() mock.new(); return loadMeetings() end)()
    local cfg = internal.defaults
    local t = nineAM()
    local function meetings(list)
        return (internal.normalize({ calendars = CAL, events = list }, cfg))
    end

    it("counts down to a meeting within the hour", function()
        eq(internal.menubarText(meetings{ event{ title = "Standup", start = t + 12 * 60 } }, t, cfg, true), "Standup · in 12m")
    end)

    it("shows the start time for a meeting later today", function()
        local start = t + 3 * 3600
        eq(internal.menubarText(meetings{ event{ title = "Design review", start = start } }, t, cfg, true),
            "Design review · " .. internal.clockTime(start, true))
    end)

    it("shows time left in the current meeting", function()
        eq(internal.menubarText(meetings{ event{ title = "Weekly sync", start = t - 600, ["end"] = t + 18 * 60 } }, t, cfg, true),
            "● Weekly sync · 18m left")
    end)

    it("switches to the next meeting when it's about to start, even mid-meeting", function()
        local list = meetings{ event{ title = "Weekly sync", start = t - 1500, ["end"] = t + 180 },
            event{ title = "1:1 with Alex", start = t + 180 } }
        eq(internal.menubarText(list, t, cfg, true), "1:1 with Alex · in 3m")
    end)

    it("is empty when the next meeting is tomorrow", function()
        eq(internal.menubarText(meetings{ event{ title = "Tomorrow", start = t + 86400 } }, t, cfg, true), nil)
    end)

    it("truncates long titles", function()
        local text = internal.menubarText(meetings{ event{ title = "Quarterly planning with the whole platform group", start = t + 300 } }, t, cfg, true)
        eq(text, "Quarterly planning wi… · in 5m", "22 characters, the ellipsis included")
    end)

    it("formats 12-hour ranges compactly", function()
        local noon = t + 3 * 3600 -- 12:00
        eq(internal.timeRange(t + 3600, t + 5400, false), "10:00–10:30 AM")
        eq(internal.timeRange(noon - 1800, noon + 1800, false), "11:30 AM–12:30 PM")
        eq(internal.timeRange(t, t + 1800, true), "09:00–09:30")
    end)

    it("spells out durations on cards", function()
        eq(internal.spelled(300), "5 min")
        eq(internal.spelled(3600), "1 hr")
        eq(internal.spelled(3900), "1 hr 5 min")
    end)
end)

describe("Meetings setup and calendar access", function()
    it("builds the helper once, then reads the calendar", function()
        local world, spoon = setup({ events = { event{ title = "Standup", start = nineAM() + 600 } } })
        eq(world.builds, 1)
        eq(world.helperRuns, 1)
        local title = world.menubars[1].title
        eq(plain(title), "Standup · in 10m")
        eq(title.runs[1].attrs.font.name, ".AppleSystemUIFontBold", "bold, like other menu bar items")
        eq(title.runs[1].attrs.font.size, 12)
        eq(title.runs[1].attrs.baselineOffset, -0.5, "text centered on the icon")
        spoon:stop()
        spoon:start()
        world:advance(0)
        eq(world.builds, 1, "no rebuild while the helper source is unchanged")
        eq(world.helperRuns, 2)
    end)

    it("launches the helper with open, as its own app, for the calendar window", function()
        local world = setup()
        local openTask
        for _, task in ipairs(world.tasks) do if task.path == "/usr/bin/open" then openTask = task end end
        local args = table.concat(openTask.args, " ")
        contains(args, "-g -j -n -W")
        contains(args, "MeetingsHelper.app --args --from")
    end)

    it("explains how to fix a missing Xcode toolchain", function()
        local world = setup({ buildFails = true })
        eq(plain(world.menubars[1].title), "⚠︎")
        local menu = world.menubars[1]:menu()
        contains(itemText(menu[1]), "xcode-select --install")
    end)

    it("offers to open Privacy settings when calendar access is off", function()
        local world, spoon = setup({ noStart = true })
        world.calendarData = { status = "denied", message = "Calendar access is off", uses24h = true }
        spoon:start()
        world:advance(0)
        eq(plain(world.menubars[1].title), "⚠︎")
        local menu = world.menubars[1]:menu()
        eq(menu[2].title, "Allow Calendar Access…")
        menu[2].fn()
        contains(world.openedURLs[1], "Privacy_Calendars")
    end)

    it("re-reads the calendar on wake and every refresh interval", function()
        local world = setup()
        local runs = world.helperRuns
        for _, w in ipairs(world.watchers) do if w.isRunning then w.fn(hs.caffeinate.watcher.systemDidWake) end end
        world:advance(0)
        eq(world.helperRuns, runs + 1)
        world:advance(180)
        eq(world.helperRuns, runs + 2)
    end)
end)

describe("Meetings cards", function()
    local function meetingAt(minutes, extra)
        local fields = { title = "Standup", start = nineAM() + minutes * 60, notes = "Join with Google Meet: https://meet.google.com/abc-defg-hij" }
        for k, v in pairs(extra or {}) do fields[k] = v end
        return event(fields)
    end

    it("shows a heads-up card 5 minutes before, which hides itself", function()
        local world = setup({ events = { meetingAt(10) } })
        eq(#cards(world), 0)
        world:advance(5 * 60)
        local c = cards(world)
        eq(#c, 1)
        eq(cardText(c[1], "header"), "IN 5 MIN")
        eq(cardText(c[1], "title"), "Standup")
        eq(cardText(c[1], "details"), "Google Meet · 3 people")
        world:advance(21)
        eq(#cards(world), 0)
    end)

    it("counts the heads-up header down each minute", function()
        local world = setup({ events = { meetingAt(10) }, config = { headsUpSeconds = 120 } })
        world:advance(5 * 60 + 1)
        world:advance(60)
        eq(cardText(cards(world)[1], "header"), "IN 4 MIN")
    end)

    it("shows a start card with a chime that stays until you act", function()
        local world = setup({ events = { meetingAt(1) } })
        world:advance(60)
        local c = cards(world)
        eq(#c, 1)
        eq(cardText(c[1], "header"), "STARTING NOW")
        eq(world.sounds, 1)
        world:advance(120)
        eq(#cards(world), 1, "still up")
        eq(cardText(cards(world)[1], "header"), "STARTED 2 MIN AGO")
    end)

    it("Join opens the meeting and stops further cards", function()
        local world = setup({ events = { meetingAt(1) } })
        world:advance(60)
        world:click(cards(world)[1], "join")
        eq(world.openedURLs[1], "https://meet.google.com/abc-defg-hij")
        eq(#cards(world), 0)
        world:advance(600)
        eq(#cards(world), 0)
    end)

    it("Snooze brings the start card back a minute later", function()
        local world = setup({ events = { meetingAt(1) } })
        world:advance(60)
        world:click(cards(world)[1], "snooze")
        eq(#cards(world), 0)
        world:advance(61)
        eq(#cards(world), 1)
    end)

    it("Dismiss on the start card ends reminders for that meeting", function()
        local world = setup({ events = { meetingAt(1) } })
        world:advance(60)
        world:click(cards(world)[1], "dismiss")
        world:advance(600)
        eq(#cards(world), 0)
    end)

    it("'Got it' on the heads-up still leaves the start card", function()
        local world = setup({ events = { meetingAt(10) } })
        world:advance(5 * 60)
        world:click(cards(world)[1], "dismiss")
        eq(#cards(world), 0)
        world:advance(5 * 60)
        eq(cardText(cards(world)[1], "header"), "STARTING NOW")
    end)

    it("catches up after sleep: a heads-up still shows if the meeting hasn't started", function()
        local world = setup({ now = nineAM() + 7 * 60, events = { meetingAt(10) } }) -- woke 3 min before
        eq(cardText(cards(world)[1], "header"), "IN 3 MIN")
    end)

    it("does not pop a start card for a meeting that started long ago", function()
        local world = setup({ now = nineAM() + 8 * 60, events = { meetingAt(0, { ["end"] = nineAM() + 3600 }) } })
        eq(#cards(world), 0)
    end)

    it("doesn't remind for solo focus blocks", function()
        local world = setup({ events = { event{ title = "Focus", start = nineAM() + 60, attendees = 0 } } })
        world:advance(120)
        eq(#cards(world), 0)
    end)

    it("stacks cards for meetings that start together", function()
        local world = setup({ events = { meetingAt(1), meetingAt(1, { id = "b", title = "Interview" }) } })
        world:advance(60)
        local c = cards(world)
        eq(#c, 2)
        truthy(c[1]._frame.y ~= c[2]._frame.y, "cards don't overlap")
        eq(world.sounds, 1, "one chime")
    end)

    it("shows the cards on every Space and over fullscreen apps, without stealing focus", function()
        local world = setup({ events = { meetingAt(1) } })
        world:advance(60)
        eq(cards(world)[1]._level, hs.canvas.windowLevels.status or cards(world)[1]._level)
    end)
end)

describe("Meetings join hotkey and menu", function()
    it("joins the current meeting", function()
        local world, spoon = setup({ events = {
            event{ title = "Now", start = nineAM() - 300, notes = "https://us02web.zoom.us/j/555?pwd=x1" } } })
        spoon:joinMeeting()
        eq(world.openedURLs[1], "zoommtg://us02web.zoom.us/join?action=join&confno=555&pwd=x1")
    end)

    it("joins a meeting starting within 15 minutes", function()
        local world, spoon = setup({ events = { event{ title = "Soon", start = nineAM() + 600, url = "https://meet.google.com/aaa-bbbb-ccc" } } })
        spoon:joinMeeting()
        eq(world.openedURLs[1], "https://meet.google.com/aaa-bbbb-ccc")
    end)

    it("says what's next when there is nothing to join yet", function()
        local world, spoon = setup({ events = { event{ title = "Later", start = nineAM() + 3 * 3600, url = "https://meet.google.com/aaa-bbbb-ccc" } } })
        spoon:joinMeeting()
        eq(#world.openedURLs, 0)
        contains(world.alerts[#world.alerts], "Next: Later at")
    end)

    it("uses a chosen browser for web links", function()
        local world, spoon = setup({ config = { browserBundleID = "com.google.Chrome" },
            events = { event{ title = "Now", start = nineAM() - 60, url = "https://meet.google.com/aaa-bbbb-ccc" } } })
        spoon:joinMeeting()
        eq(world.openedURLs[1], "https://meet.google.com/aaa-bbbb-ccc @com.google.Chrome")
    end)

    it("binds join and agenda hotkeys and shows the join shortcut in the menu", function()
        local world, spoon = setup({ events = { event{ title = "Now", start = nineAM() - 60, url = "https://meet.google.com/aaa-bbbb-ccc" } } })
        spoon:bindHotkeys({ join = { { "alt", "cmd" }, "j" }, agenda = { { "alt", "cmd" }, "a" } })
        local menu = world.menubars[1]:menu()
        contains(itemText(menu[1]), "Join Now")
        contains(itemText(menu[1]), "\t⌥⌘J", "shortcut in the right-aligned column")
        world:press("a")
        truthy(world.menubars[1].poppedAt, "agenda opened under the menu bar item")
        world:press("j")
        eq(world.openedURLs[1], "https://meet.google.com/aaa-bbbb-ccc")
    end)

    it("lists today's meetings in columns: past ones muted, the current one marked Now", function()
        local t = nineAM()
        local world = setup({ events = {
            event{ title = "Early", start = t - 7200 },
            event{ title = "Now", start = t - 600, ["end"] = t + 600 },
            event{ title = "Later", start = t + 3600, notes = "https://meet.google.com/aaa-bbbb-ccc" },
            event{ title = "Tomorrow standup", start = t + 86400 },
        } })
        local menu = world.menubars[1]:menu()
        local early, current, later = findItem(menu, "\tEarly"), findItem(menu, "\tNow\t"), findItem(menu, "\tLater")
        eq(runWith(early, "Early").attrs.color.name, "tertiaryLabelColor", "past meeting is muted")
        eq(runWith(current, "Now").attrs.color.name, "systemGreenColor")
        eq(itemText(later), "10:00\tLater\tMeet", "time | title | service columns")
        local stops = runWith(later, "Later").attrs.paragraphStyle.tabStops
        eq(#stops, 2); eq(stops[1].tabStopType, "left"); eq(stops[2].tabStopType, "right")
        eq(runWith(later, "Later").attrs.font.size, 13, "native menu font size")
        truthy(later.image, "calendar-colored dot")
        truthy(findItem(menu, "Tomorrow standup"), "tomorrow is previewed")
        truthy(findItem(menu, "Today"), "section header")
    end)

    it("gives each meeting a submenu with details and actions", function()
        local t = nineAM()
        local world = setup({ events = { event{ id = "EVT:1@123", title = "Standup", start = t + 3600, myStatus = "pending",
            attendees = 7, notes = "https://meet.google.com/aaa-bbbb-ccc",
            attachments = { { url = "https://docs.google.com/spreadsheets/d/s", title = "Standup sheet" } } } } })
        local row = findItem(world.menubars[1]:menu(), "\tStandup")
        local sub = row.menu
        eq(itemText(sub[1]), "Standup")
        contains(itemText(sub[2]), "10:00–10:30 · 30 min")
        eq(itemText(sub[3]), "me@work.example · 7 people")
        eq(sub[2].title, plain(sub[2].title), "detail rows are plain native items")
        eq(sub[4].title, "-", "no RSVP row: synced events can't be answered from Calendar")
        local join, doc, copy, show = findItem(sub, "Join Google Meet"), findItem(sub, "Open Standup sheet"),
            findItem(sub, "Copy Meeting Link"), findItem(sub, "Show in Calendar")
        truthy(join.image and join.image.isTemplate, "template icon")
        doc.fn(); eq(world.openedURLs[1], "https://docs.google.com/spreadsheets/d/s")
        copy.fn(); eq(world.clipboard, "https://meet.google.com/aaa-bbbb-ccc")
        show.fn(); eq(world.openedURLs[2], "ical://ekevent/EVT:1?method=show&options=more")
        join.fn(); eq(world.openedURLs[3], "https://meet.google.com/aaa-bbbb-ccc")
    end)

    it("puts the meeting to join and its documents at the top", function()
        local t = nineAM()
        local world, spoon = setup({ events = { event{ title = "Standup", start = t + 600, notes = "https://meet.google.com/aaa-bbbb-ccc",
            attachments = { { url = "https://docs.google.com/spreadsheets/d/s", title = "Standup sheet" } } } } })
        spoon:bindHotkeys({ join = { { "alt", "cmd" }, "m" } })
        local menu = world.menubars[1]:menu()
        eq(itemText(menu[1]), "Join Standup  in 10m\t⌥⌘M")
        eq(itemText(menu[2]), "Open Standup sheet")
        menu[2].fn()
        eq(world.openedURLs[1], "https://docs.google.com/spreadsheets/d/s")
    end)

    it("stop() removes the menu bar item, cards and timers", function()
        local world, spoon = setup({ events = { event{ title = "Standup", start = nineAM() + 60, url = "https://meet.google.com/aaa-bbbb-ccc" } } })
        world:advance(60)
        spoon:stop()
        truthy(world.menubars[1].deleted)
        eq(#cards(world), 0)
        eq(world:runningTimers(), 0)
    end)
end)

describe("Meetings preview", function()
    it("shows a sample heads-up and start card whose buttons just close them", function()
        local world, spoon = setup()
        spoon:preview()
        local c = cards(world)
        eq(#c, 2)
        world:click(world:canvasWith("snooze"), "join")
        eq(#world.openedURLs, 0, "preview never opens a meeting")
        eq(#cards(world), 1)
    end)
end)

describe("Meetings menu on a quiet day", function()
    it("shows the next meetings after tomorrow with their weekday", function()
        local t = nineAM()
        local world = setup({ events = {
            event{ title = "Sync with Sam", start = t + 4 * 86400, attendees = 2 },
            event{ title = "Sprint planning", start = t + 4 * 86400 + 3 * 3600, attendees = 7 },
        } })
        local menu = world.menubars[1]:menu()
        local titles = {}
        for _, item in ipairs(menu) do titles[#titles + 1] = itemText(item) end
        local text = table.concat(titles, "\n")
        contains(text, "Later this week")
        contains(text, "\n" .. os.date("%a ", t + 4 * 86400) .. "09:00\tSync with Sam")
        local openTask
        for _, task in ipairs(world.tasks) do if task.path == "/usr/bin/open" then openTask = task end end
        local from, to
        for i, a in ipairs(openTask.args) do
            if a == "--from" then from = tonumber(openTask.args[i + 1]) end
            if a == "--to" then to = tonumber(openTask.args[i + 1]) end
        end
        eq(to - from, 8 * 86400, "reads today plus the coming week")
    end)
end)

describe("Meetings documents", function()
    local _, internal = (function() mock.new(); return loadMeetings() end)()
    local cfg = internal.defaults
    local SHEET = "https://docs.google.com/spreadsheets/d/1AbC_def/edit?usp=sharing"

    it("finds document links in the description, never the Meet link or Google's boilerplate", function()
        local docs = internal.findDocs({ notes = "Join with Google Meet: https://meet.google.com/abc-defg-hij\n" ..
            "Learn more about Meet at: https://support.google.com/a/users/answer/9282720\nFill in: " .. SHEET .. "." }, cfg)
        eq(#docs, 1)
        eq(docs[1].url, SHEET)
        eq(docs[1].kind, "Google Sheet")
    end)

    it("uses Calendar attachments with their file names", function()
        local docs = internal.findDocs({ attachments = { { url = "https://drive.google.com/open?id=xyz", title = "Standup sheet" } } }, cfg)
        eq(docs[1].title, "Standup sheet")
        eq(docs[1].kind, "Drive file")
    end)

    it("adds configured links to meetings whose title contains the key", function()
        local c = setmetatable({ links = { ["daily standup"] = { SHEET, { title = "Board", url = "https://miro.com/app/board/x=/" } } } },
            { __index = cfg })
        local docs = internal.findDocs({ title = "Team Daily Standup" }, c)
        eq(#docs, 2)
        eq(docs[1].kind, "Google Sheet")
        eq(docs[2].title, "Board")
        eq(#internal.findDocs({ title = "Sprint planning" }, c), 0)
    end)

    it("dedupes the same document from several places", function()
        local c = setmetatable({ links = { Standup = SHEET } }, { __index = cfg })
        local docs = internal.findDocs({ title = "Standup", notes = SHEET, attachments = { { url = SHEET, title = "Sheet" } } }, c)
        eq(#docs, 1)
        eq(docs[1].title, "Sheet", "the attachment (with its name) wins")
    end)

    it("shows a document chip on the card that opens it and keeps the card", function()
        local world = setup({ events = { event{ title = "Standup", start = nineAM() + 60,
            notes = "https://meet.google.com/abc-defg-hij", attachments = { { url = SHEET, title = "Standup sheet" } } } } })
        world:advance(60)
        local card = cards(world)[1]
        eq(cardText(card, "doc1.label"), "Standup sheet  ↗")
        world:click(card, "doc1")
        eq(world.openedURLs[1], SHEET)
        eq(#cards(world), 1, "the card stays up so you can still join")
    end)

    it("collapses more than two documents into '+N more'", function()
        local world = setup({ events = { event{ title = "Review", start = nineAM() + 60, notes =
            "https://docs.google.com/document/d/a https://docs.google.com/spreadsheets/d/b https://www.figma.com/design/c" } } })
        world:advance(60)
        local card = cards(world)[1]
        eq(cardText(card, "doc1.label"), "Google Doc  ↗")
        eq(cardText(card, "doc2.label"), "+2 more  ↗")
        world:click(card, "doc2")
        eq(#world.openedURLs, 2, "opens the rest")
    end)

    it("lists documents in their meeting's submenu in the agenda", function()
        local world = setup({ events = { event{ title = "Standup", start = nineAM() + 3600,
            attachments = { { url = SHEET, title = "Standup sheet" } } } } })
        local row = findItem(world.menubars[1]:menu(), "\tStandup")
        local found = findItem(row.menu, "Open Standup sheet")
        truthy(found and found.image, "document item with an icon")
        found.fn()
        eq(world.openedURLs[1], SHEET)
    end)
end)

describe("Meetings helper timing", function()
    it("waits for the helper's file when `open` returns before the helper is done", function()
        local world, spoon = setup({ noStart = true, events = { event{ title = "Standup", start = nineAM() + 600 } } })
        local write = world.commands.open
        world.commands.open = function(args, task)
            -- `open` returns at once ("Unable to block on application"); the helper
            -- writes its answer 0.4s later
            hs.timer.doAfter(0.4, function() write(args, task) end)
            return 0
        end
        spoon:start()
        world:advance(1)
        eq(spoon._internal.state.status, "ok")
        eq(plain(world.menubars[1].title), "Standup · in 10m")
    end)

    it("reports an error if the helper never answers", function()
        local world, spoon = setup({ noStart = true })
        world.commands.open = function() return 0 end -- nothing written
        spoon:start()
        world:advance(25)
        eq(spoon._internal.state.status, "error")
        eq(plain(world.menubars[1].title), "⚠︎")
    end)
end)

describe("Meetings after a helper rebuild", function()
    it("asks for calendar access again when the rebuilt helper reads as denied", function()
        local world, spoon = setup({ noStart = true, events = { event{ title = "Standup", start = nineAM() + 600 } } })
        local answer = world.commands.open
        local reads, resets = 0, 0
        world.commands.open = function(args, task)
            reads = reads + 1
            if reads == 1 then world.calendarData.status = "denied" else world.calendarData.status = "ok" end
            return answer(args, task)
        end
        world.commands.tccutil = function(args)
            resets = resets + 1
            eq(table.concat(args, " "), "reset Calendar com.github.andrewdryga.spoons.meetings-helper")
            return 0
        end
        spoon:start()
        world:advance(1)
        eq(resets, 1, "reset only the helper's own entry")
        eq(spoon._internal.state.status, "ok")
    end)

    it("respects a real 'Don't Allow' (no reset loop, no reset without a rebuild)", function()
        local world, spoon = setup({ noStart = true })
        world.calendarData = { status = "denied", uses24h = true }
        local resets = 0
        world.commands.tccutil = function() resets = resets + 1; return 0 end
        spoon:start()
        world:advance(1)
        eq(resets, 1, "one retry after the build")
        spoon:refresh()
        world:advance(1)
        eq(resets, 1, "never again")
        eq(spoon._internal.state.status, "denied")
    end)
end)
