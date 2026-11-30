--- === Meetings ===
---
--- Never miss a meeting: a menu bar countdown, a heads-up card before each meeting
--- and a card when it starts, both with one-click Join, and a hotkey that joins the
--- current or next meeting (Google Meet, Zoom, Teams, Webex, Slack huddles, FaceTime).
---
--- Reads every calendar in macOS Calendar (Google, iCloud, Exchange, ...) through a
--- tiny helper app the spoon builds on first use (needs Xcode Command Line Tools:
--- `xcode-select --install`). macOS asks once to allow calendar access.
---
--- Download: [https://github.com/AndrewDryga/spoons/raw/main/Meetings.spoon.zip](https://github.com/AndrewDryga/spoons/raw/main/Meetings.spoon.zip)

local obj = {}
obj.__index = obj

-- Metadata
obj.name = "Meetings"
obj.version = "1.0.0"
obj.author = "Andrew Dryga"
obj.homepage = "https://github.com/AndrewDryga/spoons"
obj.license = "MIT - https://opensource.org/licenses/MIT"

---@diagnostic disable-next-line: undefined-global, lowercase-global
hs = hs or {}

obj.logger = hs.logger.new("Meetings")

local SPOON_DIR = debug.getinfo(1, "S").source:match("^@(.*/)") or "./"
local HELPER_SOURCE = SPOON_DIR .. "MeetingsHelper.swift"
local HELPER_BUNDLE_ID = "com.github.andrewdryga.spoons.meetings-helper"
local PRIVACY_URL = "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars"
local ZOOM_BUNDLE_ID = "us.zoom.xos"
local TEAMS_BUNDLE_IDS = { "com.microsoft.teams2", "com.microsoft.teams" }

local DEFAULTS = {
    refreshInterval = 180,   -- s between calendar reads (also on wake and on demand)
    headsUpMinutes = 5,      -- heads-up card this many minutes before a meeting (0 = off)
    headsUpSeconds = 20,     -- the heads-up card hides itself after this long
    startCard = true,        -- a card when a meeting starts, until you join or dismiss it
    startCardMinutes = 10,   -- ...or until this long after the start
    snoozeSeconds = 60,      -- "Snooze" brings the start card back after this long
    joinWindowMinutes = 15,  -- the join hotkey also joins a meeting starting this soon
    sound = "Glass",         -- played when a meeting starts (false = silent)
    calendars = nil,         -- only these calendar titles (nil = all calendars)
    ignoreCalendars = { "Birthdays", "Holidays", "US Holidays", "Siri Suggestions",
        "Found in Natural Language", "Scheduled Reminders" },
    remindSoloEvents = false, -- remind for events with no other people and no meeting link
    browserBundleID = nil,   -- open web meeting links in this browser (nil = default browser)
    links = nil,             -- extra documents per meeting: { ["Daily Standup"] = { "https://..." } }
    menubar = true,
    titleMaxLength = 22,     -- longest menu bar title, "…" included
}

-- Every option, including those whose default is nil (pairs() would skip them).
local OPTIONS = { "refreshInterval", "headsUpMinutes", "headsUpSeconds", "startCard", "startCardMinutes",
    "snoozeSeconds", "joinWindowMinutes", "sound", "calendars", "ignoreCalendars", "remindSoloEvents",
    "browserBundleID", "links", "menubar", "titleMaxLength" }

local config = nil

local state = {
    events = {},          -- normalized events for the coming week, sorted by start
    allDay = {},          -- all-day events (listed, never alerted)
    uses24h = true,
    status = "starting",  -- starting | building | ok | denied | error
    message = nil,
    updatedAt = nil,
    refreshing = false,
    shown = {},           -- "<id>:headsUp" / "<id>:start" -> true once shown
    dismissed = {},       -- event id -> true: no more cards for it
    snoozedUntil = {},    -- event id -> time the start card may come back
    cards = {},           -- event id -> { canvas, kind, event, hideTimer, ... }
    menubar = nil,
    alertTimer = nil,
    tickTimer = nil,
    refreshTimer = nil,
    wakeWatcher = nil,
    hotkeys = {},
    zoomInstalled = false,
    teamsInstalled = false,
    started = false,
}

local function log(...)
    if obj.logger and obj.logger.d then obj.logger.d(...) end
end

local function now()
    return hs.timer.secondsSinceEpoch()
end

-- os.date needs whole seconds (Lua 5.4 rejects floats like secondsSinceEpoch()).
local function date(format, t)
    return os.date(format, math.floor(t))
end

local function num(value, default)
    return type(value) == "number" and value or default
end

local function cancelTimer(timer)
    if timer then pcall(function() timer:stop() end) end
    return nil
end

local function normalizeMods(mods)
    local out = {}
    for _, m in ipairs(type(mods) == "table" and mods or {}) do
        if type(m) == "string" and m ~= "" then out[#out + 1] = m end
    end
    return out
end

--------------------------------------------------------------------------------
-- Meeting links
--------------------------------------------------------------------------------

local URL_TAIL = "[^%s\"'<>%)%]]*"
local SERVICES = {
    { name = "Google Meet", pattern = "https?://meet%.google%.com/[%w%-]+" .. URL_TAIL },
    { name = "Zoom", pattern = "https?://[%w%.%-]*zoom%.us/[jw]/%d+" .. URL_TAIL },
    { name = "Zoom", pattern = "https?://[%w%.%-]*zoomgov%.com/[jw]/%d+" .. URL_TAIL },
    { name = "Teams", pattern = "https?://teams%.microsoft%.com/l/meetup%-join/" .. URL_TAIL },
    { name = "Teams", pattern = "https?://teams%.live%.com/meet/" .. URL_TAIL },
    { name = "Webex", pattern = "https?://[%w%.%-]*webex%.com/[%w%.%-/]*j%.php" .. URL_TAIL },
    { name = "Webex", pattern = "https?://[%w%.%-]*webex%.com/meet/" .. URL_TAIL },
    { name = "Slack huddle", pattern = "https?://app%.slack%.com/huddle/" .. URL_TAIL },
    { name = "FaceTime", pattern = "https?://facetime%.apple%.com/join" .. URL_TAIL },
    { name = "Whereby", pattern = "https?://whereby%.com/[%w%-]+" .. URL_TAIL },
    { name = "Around", pattern = "https?://meet%.around%.co/" .. URL_TAIL },
}

local function cleanURL(url)
    url = url:gsub("&amp;", "&")
    return (url:gsub("[%.,;:!%?]+$", "")) -- sentence punctuation after a link
end

--- The meeting link of an event: { url, service } or nil. Looks at the event's URL,
--- then its location, then its notes (where Google puts "Join with Google Meet").
local function findJoinLink(event)
    for _, key in ipairs({ "url", "location", "notes" }) do -- (not ipairs over values: nil stops it)
        local field = event[key]
        if type(field) == "string" and field ~= "" then
            for _, service in ipairs(SERVICES) do
                local url = field:match(service.pattern)
                if url then return { url = cleanURL(url), service = service.name } end
            end
        end
    end
    return nil
end

--------------------------------------------------------------------------------
-- Document links (a sheet the meeting fills in, an agenda doc, ...)
--------------------------------------------------------------------------------

local DOC_TYPES = {
    { kind = "Google Sheet", pattern = "https?://docs%.google%.com/spreadsheets/" .. URL_TAIL },
    { kind = "Google Doc", pattern = "https?://docs%.google%.com/document/" .. URL_TAIL },
    { kind = "Google Slides", pattern = "https?://docs%.google%.com/presentation/" .. URL_TAIL },
    { kind = "Google Form", pattern = "https?://docs%.google%.com/forms/" .. URL_TAIL },
    { kind = "Google Form", pattern = "https?://forms%.gle/" .. URL_TAIL },
    { kind = "Drive file", pattern = "https?://drive%.google%.com/" .. URL_TAIL },
    { kind = "Notion", pattern = "https?://[%w%-%.]*notion%.so/" .. URL_TAIL },
    { kind = "Notion", pattern = "https?://[%w%-%.]*notion%.site/" .. URL_TAIL },
    { kind = "Figma", pattern = "https?://[%w%.]*figma%.com/%a+/" .. URL_TAIL },
    { kind = "Miro", pattern = "https?://miro%.com/app/board/" .. URL_TAIL },
    { kind = "Airtable", pattern = "https?://airtable%.com/" .. URL_TAIL },
    { kind = "Coda", pattern = "https?://coda%.io/d/" .. URL_TAIL },
    { kind = "Confluence", pattern = "https?://[%w%-]+%.atlassian%.net/wiki/" .. URL_TAIL },
    { kind = "Dropbox", pattern = "https?://[%w%.]*dropbox%.com/scl/" .. URL_TAIL },
    { kind = "Dropbox", pattern = "https?://[%w%.]*dropbox%.com/s/" .. URL_TAIL },
    { kind = "OneDrive", pattern = "https?://[%w%-%.]*sharepoint%.com/" .. URL_TAIL },
    { kind = "OneDrive", pattern = "https?://onedrive%.live%.com/" .. URL_TAIL },
    { kind = "Quip", pattern = "https?://[%w%-%.]*quip%.com/" .. URL_TAIL },
}

local function docKind(url)
    for _, t in ipairs(DOC_TYPES) do
        if url:match("^" .. t.pattern) then return t.kind end
    end
    return "File"
end

--- Documents for an event: { { url, title, kind } }, from (in order) Calendar
--- attachments, links in the URL/location/notes, and `links` configured for
--- meetings whose title contains a given text. Deduplicated by URL.
local function findDocs(event, cfg)
    local docs, seen = {}, {}
    local function add(url, title, kind)
        if not url or url == "" then return end
        url = cleanURL(url)
        if seen[url] then return end
        seen[url] = true
        docs[#docs + 1] = { url = url, title = (title and title ~= "") and title or nil, kind = kind or docKind(url) }
    end
    for _, file in ipairs(type(event.attachments) == "table" and event.attachments or {}) do
        add(file.url, file.title)
    end
    for _, key in ipairs({ "url", "location", "notes" }) do
        local field = event[key]
        if type(field) == "string" and field ~= "" then
            local found = {} -- in the order they appear in the text
            for _, t in ipairs(DOC_TYPES) do
                local from = 1
                while true do
                    local first, last = field:find(t.pattern, from)
                    if not first then break end
                    found[#found + 1] = { at = first, url = field:sub(first, last), kind = t.kind }
                    from = last + 1
                end
            end
            table.sort(found, function(a, b) return a.at < b.at end)
            for _, f in ipairs(found) do add(f.url, nil, f.kind) end
        end
    end
    local title = (event.title or ""):lower()
    for match, list in pairs(type(cfg.links) == "table" and cfg.links or {}) do
        if title:find(tostring(match):lower(), 1, true) then
            for _, link in ipairs(type(list) == "table" and list or { list }) do
                if type(link) == "table" then add(link.url, link.title) else add(link) end
            end
        end
    end
    return docs
end

--- A short label for a document: its name, else its kind ("Google Sheet").
local function docLabel(doc)
    return doc.title or doc.kind
end

--- The URL to open for a meeting link: Zoom and Teams links open their app
--- directly when it's installed, instead of a browser tab that then asks.
local function launchURL(link, zoomInstalled, teamsInstalled)
    if link.service == "Zoom" and zoomInstalled then
        local host, id, rest = link.url:match("^https?://([%w%.%-]+)/[jw]/(%d+)(.*)$")
        if host then
            local pwd = rest and rest:match("[?&]pwd=([%w%.%-_]+)")
            return string.format("zoommtg://%s/join?action=join&confno=%s%s", host, id, pwd and ("&pwd=" .. pwd) or "")
        end
    elseif link.service == "Teams" and teamsInstalled then
        return (link.url:gsub("^https?://", "msteams://"))
    end
    return link.url
end

--------------------------------------------------------------------------------
-- Events: normalize, filter, format
--------------------------------------------------------------------------------

local function listSet(list)
    local set = {}
    for _, value in ipairs(type(list) == "table" and list or {}) do set[value] = true end
    return set
end

--- Turn the helper's JSON into sorted events. Returns events, allDay. Hidden:
--- canceled and declined events, and calendars filtered out by config. An event
--- is a "meeting" (it gets cards and the menu bar countdown) if other people are
--- invited or it has a meeting link, or always with remindSoloEvents.
local function normalize(data, cfg)
    local calendars = {}
    for _, cal in ipairs(data.calendars or {}) do calendars[cal.id] = cal end
    local only = cfg.calendars and listSet(cfg.calendars) or nil
    local ignore = listSet(cfg.ignoreCalendars)

    local events, allDay = {}, {}
    for _, e in ipairs(data.events or {}) do
        local cal = calendars[e.calendarId] or {}
        local calTitle = cal.title or ""
        local hidden = e.status == "canceled" or e.myStatus == "declined"
            or ignore[calTitle] or (only and not only[calTitle])
        if not hidden then
            local event = {
                id = e.id, title = (e.title ~= "" and e.title) or "Untitled event",
                start = e.start, ["end"] = e["end"], allDay = e.allDay == true,
                calendar = calTitle, color = cal.color, location = e.location,
                attendees = tonumber(e.attendees) or 0, myStatus = e.myStatus,
                tentative = e.myStatus == "tentative" or e.myStatus == "pending",
            }
            event.join = findJoinLink(e)
            event.docs = findDocs(e, cfg)
            event.isMeeting = not event.allDay
                and (cfg.remindSoloEvents or event.attendees > 1 or event.join ~= nil)
            if event.allDay then allDay[#allDay + 1] = event else events[#events + 1] = event end
        end
    end
    table.sort(events, function(a, b)
        if a.start ~= b.start then return a.start < b.start end
        return a.title < b.title
    end)
    return events, allDay
end

-- "Mon, Nov 30" (built by hand: Lua's os.date rejects "%-d").
local function dayLabel(t)
    return date("%a, %b ", t) .. tonumber(date("%d", t))
end

local function startOfDay(t)
    local d = date("*t", t)
    return os.time({ year = d.year, month = d.month, day = d.day, hour = 0, min = 0, sec = 0 })
end

local function sameDay(a, b) return startOfDay(a) == startOfDay(b) end

--- "14:05" or "2:05 PM".
local function clockTime(t, uses24h)
    if uses24h then return date("%H:%M", t) end
    local h = tonumber(date("%H", t))
    return string.format("%d:%s %s", (h % 12 == 0) and 12 or h % 12, date("%M", t), h < 12 and "AM" or "PM")
end

--- "10:00–10:30" / "10:00–10:30 AM" / "11:30 AM–12:30 PM".
local function timeRange(a, b, uses24h)
    if uses24h then return clockTime(a, true) .. "–" .. clockTime(b, true) end
    local sa, sb = clockTime(a, false), clockTime(b, false)
    if sa:sub(-2) == sb:sub(-2) then return sa:sub(1, -4) .. "–" .. sb end
    return sa .. "–" .. sb
end

--- Minutes, rounded up: "now", "12m", "1h", "1h 5m".
local function duration(seconds)
    local m = math.ceil(seconds / 60)
    if m <= 0 then return "now" end
    if m < 60 then return m .. "m" end
    local h, r = m // 60, m % 60
    return r == 0 and (h .. "h") or (h .. "h " .. r .. "m")
end

--- Spelled out for card headers: "5 min", "1 hr", "1 hr 5 min".
local function spelled(seconds)
    local m = math.max(1, math.ceil(seconds / 60))
    if m < 60 then return m .. " min" end
    local h, r = m // 60, m % 60
    return r == 0 and (h .. " hr") or (h .. " hr " .. r .. " min")
end

local function truncate(text, limit)
    if (utf8.len(text) or #text) <= limit then return text end
    local cut = utf8.offset(text, limit) or (limit + 1)
    return text:sub(1, cut - 1):gsub("%s+$", "") .. "…"
end

local function currentMeeting(events, t)
    local current
    for _, e in ipairs(events) do
        if e.isMeeting and e.start <= t and t < e["end"] then current = e end -- latest started
    end
    return current
end

local function nextMeeting(events, t)
    for _, e in ipairs(events) do
        if e.isMeeting and e.start > t then return e end
    end
end

--- The menu bar text, or nil for "nothing to show" (icon only).
---   in a meeting:           "● Standup · 18m left"
---   next starts very soon:  "Design review · in 3m" (wins over the current one)
---   next within the hour:   "Standup · in 12m"
---   next later today:       "Standup · 14:00"
local function menubarText(events, t, cfg, uses24h)
    local current, upcoming = currentMeeting(events, t), nextMeeting(events, t)
    local soon = upcoming and (upcoming.start - t) <= math.max(cfg.headsUpMinutes, 1) * 60
    local limit = cfg.titleMaxLength
    if upcoming and (soon or not current) and sameDay(upcoming.start, t) then
        local left = upcoming.start - t
        if left <= 3600 then
            return truncate(upcoming.title, limit) .. " · in " .. duration(left)
        end
        return truncate(upcoming.title, limit) .. " · " .. clockTime(upcoming.start, uses24h)
    end
    if current then
        return "● " .. truncate(current.title, limit) .. " · " .. duration(current["end"] - t) .. " left"
    end
    return nil
end

--- Cards due now or later: { at, kind = "headsUp"|"start", event, deadline }.
--- A card is due from `at` until `deadline`, so after sleep or a reload a heads-up
--- still shows if the meeting hasn't started, but a long-started meeting doesn't
--- pop a start card.
local function alertPlan(events, cfg, shown, dismissed, snoozedUntil)
    local plan = {}
    for _, e in ipairs(events) do
        if e.isMeeting and not dismissed[e.id] then
            if cfg.headsUpMinutes > 0 and not shown[e.id .. ":headsUp"] then
                plan[#plan + 1] = { at = e.start - cfg.headsUpMinutes * 60, deadline = e.start,
                    kind = "headsUp", event = e }
            end
            if cfg.startCard then
                local snoozed = snoozedUntil[e.id]
                if snoozed then
                    plan[#plan + 1] = { at = snoozed, deadline = e.start + cfg.startCardMinutes * 60,
                        kind = "start", event = e }
                elseif not shown[e.id .. ":start"] then
                    plan[#plan + 1] = { at = e.start, deadline = e.start + 60, kind = "start", event = e }
                end
            end
        end
    end
    table.sort(plan, function(a, b) return a.at < b.at end)
    return plan
end

--- The meeting the join hotkey should open: the latest-started current meeting
--- with a link, else the next one with a link starting within the join window.
local function joinTarget(events, t, cfg)
    local best
    for _, e in ipairs(events) do
        if e.join and e.start <= t and t < e["end"] then best = e end
    end
    if best then return best end
    for _, e in ipairs(events) do
        if e.join and e.start > t then
            if e.start - t <= cfg.joinWindowMinutes * 60 then return e end
            return nil
        end
    end
    return nil
end

--------------------------------------------------------------------------------
-- Opening meetings
--------------------------------------------------------------------------------

local function openURLRespectingBrowser(url)
    if url:match("^https?://") and config and config.browserBundleID then
        hs.urlevent.openURLWithBundle(url, config.browserBundleID)
    else
        hs.urlevent.openURL(url)
    end
end

local function openDoc(doc)
    log("Opening document: " .. doc.url)
    openURLRespectingBrowser(doc.url)
end

local function openMeeting(event)
    if not (event and event.join) then return false end
    local url = launchURL(event.join, state.zoomInstalled, state.teamsInstalled)
    log("Joining '" .. event.title .. "': " .. url)
    openURLRespectingBrowser(url)
    state.dismissed[event.id] = true
    return true
end

--------------------------------------------------------------------------------
-- Cards (heads-up and start)
--------------------------------------------------------------------------------

-- Same visual language as WindowQuickJump's badges: a dark HUD panel with a lime
-- accent ring, lime primary action, real font metrics for text placement.
local CARD = {
    width = 372, padding = 16, radius = 14, margin = 18, gap = 10, accent = 4,
    bg = { red = 0.110, green = 0.110, blue = 0.118, alpha = 0.96 },
    ring = { red = 0.776, green = 0.941, blue = 0.235, alpha = 0.95 },
    lime = { red = 0.776, green = 0.941, blue = 0.235, alpha = 1.0 },
    limeHover = { red = 0.866, green = 1.000, blue = 0.420, alpha = 1.0 },
    title = { red = 0.961, green = 0.961, blue = 0.969, alpha = 1.0 },
    detail = { red = 0.596, green = 0.596, blue = 0.624, alpha = 1.0 },
    button = { white = 1, alpha = 0.10 },
    buttonHover = { white = 1, alpha = 0.18 },
    buttonText = { white = 1, alpha = 0.92 },
    dark = { red = 0.110, green = 0.110, blue = 0.118, alpha = 1.0 },
    shadow = { red = 0, green = 0, blue = 0, alpha = 0.40 },
    font = ".AppleSystemUIFont", bold = ".AppleSystemUIFontBold",
}

local metricsCache = {}
local function fontMetrics(size)
    if metricsCache[size] then return metricsCache[size] end
    local ok, info = pcall(function() return hs.styledtext.fontInfo({ name = CARD.font, size = size }) end)
    local m
    if ok and type(info) == "table" and info.ascender and info.capHeight then
        m = { ascender = info.ascender, descender = info.descender, capHeight = info.capHeight }
    else
        m = { ascender = size * 0.9668, descender = -size * 0.2109, capHeight = size * 0.7046 }
    end
    metricsCache[size] = m
    return m
end

-- Top of a text frame that centers capital letters on `centerY` (baseline on the
-- 2x pixel grid, leaning up a hair: geometrically centered caps read low).
local function textTop(centerY, size)
    local m = fontMetrics(size)
    return math.floor((centerY + m.capHeight / 2) * 2) / 2 - m.ascender
end

local function lineHeight(size)
    local m = fontMetrics(size)
    return math.ceil(m.ascender - m.descender) + 1
end

local function measure(text, size, font)
    local s = hs.drawing.getTextDrawingSize(text, { font = font or CARD.font, size = size })
    return math.ceil(s.w)
end

local function ellipsize(text, maxWidth, size, font)
    if measure(text, size, font) <= maxWidth then return text end
    local n = utf8.len(text) or #text
    local lo, hi, best = 1, n, "…"
    while lo <= hi do
        local mid = (lo + hi) // 2
        local cut = utf8.offset(text, mid + 1) or (#text + 1)
        local candidate = text:sub(1, cut - 1):gsub("%s+$", "") .. "…"
        if measure(candidate, size, font) <= maxWidth then best, lo = candidate, mid + 1 else hi = mid - 1 end
    end
    return best
end

local function hexColor(hex, alpha)
    local r, g, b = (hex or ""):match("^#(%x%x)(%x%x)(%x%x)$")
    if not r then return nil end
    return { red = tonumber(r, 16) / 255, green = tonumber(g, 16) / 255, blue = tonumber(b, 16) / 255, alpha = alpha or 1 }
end

local function cardScreen()
    local ok, screen = pcall(function()
        local front = hs.window.frontmostWindow()
        return front and front:screen()
    end)
    return (ok and screen) or hs.screen.mainScreen()
end

local function cardHeader(card, t)
    local e = card.event
    if card.kind == "headsUp" then
        local left = e.start - t
        return left > 30 and ("IN " .. spelled(left):upper()) or "STARTING NOW"
    end
    local since = t - e.start
    if since < 60 then return "STARTING NOW" end
    return "STARTED " .. spelled(since):upper() .. " AGO"
end

local function cardDetails(event)
    local parts = {}
    if event.join then parts[#parts + 1] = event.join.service end
    if event.attendees > 1 then parts[#parts + 1] = event.attendees .. " people" end
    local location = event.location
    if location and location ~= "" and not location:match("https?://") then
        parts[#parts + 1] = location:gsub("%s+", " ")
    end
    if event.tentative then parts[#parts + 1] = "you haven't accepted" end
    return table.concat(parts, " · ")
end

-- The small caps header, slightly letter-spaced (styled text where available).
local function headerText(text, size)
    if hs.styledtext and hs.styledtext.new then
        local ok, styled = pcall(hs.styledtext.new, text, {
            font = { name = CARD.bold, size = size }, color = CARD.lime, kerning = 0.6,
        })
        if ok and styled then return styled end
    end
    return text
end

local closeCard -- forward declaration (buttons close cards)

-- Index of the element with this id (canvas elements are addressed by position).
local function elementIndex(canvas, id)
    for i = 1, canvas:elementCount() do
        if canvas:elementAttribute(i, "id") == id then return i end
    end
end

--- Build and show a card. Layout (points), inside a shadow margin:
---   [accent]  IN 5 MIN   10:00–10:30           header (lime label, gray time)
---             Standup with the team            title
---             Google Meet · 6 people           details
---             [ Join ⌥⌘J ] [ Snooze ] [ Dismiss ]
local function showCard(kind, event, slot)
    local t = now()
    local m, pad, w = CARD.margin, CARD.padding, CARD.width
    local x0 = pad + CARD.accent + 10 -- text column
    local contentW = w - x0 - pad

    local headerSize, titleSize, detailSize, buttonSize = 11, 16, 12.5, 13
    local headerY, titleY, detailY = pad + 7, pad + 30, pad + 54
    local details = cardDetails(event)
    local docs = event.docs or {}
    local chipH, chipSize = 24, 12.5
    local chipsTop = (details ~= "" and detailY + 17 or titleY + 19)
    local buttonsTop = #docs > 0 and (chipsTop + chipH + 10) or chipsTop + 1
    local buttonH = 28
    local h = buttonsTop + buttonH + pad

    local screen = cardScreen()
    local sf = screen:frame()
    local frame = { x = sf.x + sf.w - w - 14 - m, y = sf.y + 10 + (slot - 1) * (h + CARD.gap) - m,
        w = w + 2 * m, h = h + 2 * m }
    local canvas = hs.canvas.new(frame)
    canvas:level(hs.canvas.windowLevels.status)
    pcall(function() canvas:behaviorByLabels({ "canJoinAllSpaces", "fullScreenAuxiliary" }) end)
    pcall(function() canvas:clickActivating(false) end)

    local card = { canvas = canvas, kind = kind, event = event, slot = slot, height = h }
    local accent = hexColor(event.color) or CARD.lime

    canvas:appendElements({
        id = "panel", type = "rectangle", action = "fill", fillColor = CARD.bg,
        roundedRectRadii = { xRadius = CARD.radius, yRadius = CARD.radius },
        frame = { x = m, y = m, w = w, h = h },
        withShadow = true, shadow = { blurRadius = 16, color = CARD.shadow, offset = { h = -4, w = 0 } },
    }, {
        id = "accent", type = "rectangle", action = "fill", fillColor = accent,
        roundedRectRadii = { xRadius = CARD.accent / 2, yRadius = CARD.accent / 2 },
        frame = { x = m + pad, y = m + pad, w = CARD.accent, h = h - 2 * pad },
    })

    local header = cardHeader(card, t)
    local headerW = measure(header, headerSize, CARD.bold)
    local range = timeRange(event.start, event["end"], state.uses24h)
    canvas:appendElements({
        id = "header", type = "text", text = headerText(header, headerSize), textFont = CARD.bold, textSize = headerSize,
        textColor = CARD.lime, frame = { x = m + x0, y = m + textTop(headerY, headerSize), w = headerW + 40, h = lineHeight(headerSize) },
    }, {
        id = "range", type = "text", text = range, textFont = CARD.font, textSize = headerSize,
        textColor = CARD.detail, textAlignment = "right",
        frame = { x = m + x0, y = m + textTop(headerY, headerSize), w = contentW, h = lineHeight(headerSize) },
    }, {
        id = "title", type = "text", text = ellipsize(event.title, contentW, titleSize, CARD.bold),
        textFont = CARD.bold, textSize = titleSize, textColor = CARD.title, textLineBreak = "clip",
        frame = { x = m + x0, y = m + textTop(titleY, titleSize), w = contentW, h = lineHeight(titleSize) },
    })
    if details ~= "" then
        canvas:appendElements({
            id = "details", type = "text", text = ellipsize(details, contentW, detailSize), textFont = CARD.font,
            textSize = detailSize, textColor = CARD.detail, textLineBreak = "clip",
            frame = { x = m + x0, y = m + textTop(detailY, detailSize), w = contentW, h = lineHeight(detailSize) },
        })
    end

    -- Document chips ("Standup sheet ↗"): open the doc, keep the card. Up to two,
    -- then a "+N more" chip that opens the rest.
    local chips = {}
    if #docs > 0 then
        local shown = #docs <= 2 and #docs or 1
        for i = 1, shown do chips[#chips + 1] = { id = "doc" .. i, docs = { docs[i] }, label = docLabel(docs[i]) } end
        if #docs > shown then
            local rest = {}
            for i = shown + 1, #docs do rest[#rest + 1] = docs[i] end
            chips[#chips + 1] = { id = "doc" .. (shown + 1), docs = rest, label = string.format("+%d more", #rest) }
        end
        local cx = m + x0
        local maxW = (contentW - 8 * (#chips - 1)) / #chips
        for _, chip in ipairs(chips) do
            local text = ellipsize(chip.label, maxW - 30, chipSize) .. "  ↗"
            local cw = math.min(maxW, measure(text, chipSize) + 22)
            canvas:appendElements({
                id = chip.id, type = "rectangle", action = "fill", fillColor = CARD.button,
                roundedRectRadii = { xRadius = 7, yRadius = 7 },
                frame = { x = cx, y = m + chipsTop, w = cw, h = chipH },
                trackMouseUp = true, trackMouseEnterExit = true,
            }, {
                id = chip.id .. ".label", type = "text", text = text, textFont = CARD.font, textSize = chipSize,
                textColor = CARD.buttonText, textAlignment = "center", textLineBreak = "clip",
                frame = { x = cx, y = m + chipsTop + textTop(chipH / 2, chipSize), w = cw, h = lineHeight(chipSize) },
            })
            chip.normal, chip.hover = CARD.button, CARD.buttonHover
            cx = cx + cw + 8
        end
    end
    card.chips = chips

    -- Buttons, left to right. Join is the primary (lime) action.
    local buttons = {}
    if event.join then
        buttons[#buttons + 1] = { id = "join", label = "Join", primary = true }
    end
    if kind == "start" then
        buttons[#buttons + 1] = { id = "snooze", label = "Snooze" }
        buttons[#buttons + 1] = { id = "dismiss", label = "Dismiss" }
    else
        buttons[#buttons + 1] = { id = "dismiss", label = "Got it" }
    end
    local bx = m + x0
    local by = m + buttonsTop
    for _, b in ipairs(buttons) do
        local bw = measure(b.label, buttonSize, CARD.bold) + 28
        canvas:appendElements({
            id = b.id, type = "rectangle", action = "fill",
            fillColor = b.primary and CARD.lime or CARD.button,
            roundedRectRadii = { xRadius = 8, yRadius = 8 },
            frame = { x = bx, y = by, w = bw, h = buttonH },
            trackMouseUp = true, trackMouseEnterExit = true,
        }, {
            id = b.id .. ".label", type = "text", text = b.label, textFont = CARD.bold, textSize = buttonSize,
            textColor = b.primary and CARD.dark or CARD.buttonText, textAlignment = "center",
            frame = { x = bx, y = by + textTop(buttonH / 2, buttonSize), w = bw, h = lineHeight(buttonSize) },
        })
        b.normal = b.primary and CARD.lime or CARD.button
        b.hover = b.primary and CARD.limeHover or CARD.buttonHover
        bx = bx + bw + 8
    end
    card.buttons = buttons

    -- Hairline ring last, so nothing covers it.
    canvas:appendElements({
        id = "ring", type = "rectangle", action = "stroke", strokeColor = CARD.ring, strokeWidth = 1,
        roundedRectRadii = { xRadius = CARD.radius - 0.5, yRadius = CARD.radius - 0.5 },
        frame = { x = m + 0.5, y = m + 0.5, w = w - 1, h = h - 1 },
    })

    canvas:mouseCallback(function(_, message, id)
        local base = type(id) == "string" and id:gsub("%.label$", "") or id
        for _, chip in ipairs(card.chips) do
            if chip.id == base then
                local index = elementIndex(canvas, chip.id)
                if message == "mouseEnter" and index then
                    canvas:elementAttribute(index, "fillColor", chip.hover)
                elseif message == "mouseExit" and index then
                    canvas:elementAttribute(index, "fillColor", chip.normal)
                elseif message == "mouseUp" and not event.preview then
                    for _, doc in ipairs(chip.docs) do openDoc(doc) end
                end
            end
        end
        for _, b in ipairs(card.buttons) do
            if b.id == base then
                local index = elementIndex(canvas, b.id)
                if message == "mouseEnter" and index then
                    canvas:elementAttribute(index, "fillColor", b.hover)
                elseif message == "mouseExit" and index then
                    canvas:elementAttribute(index, "fillColor", b.normal)
                elseif message == "mouseUp" then
                    obj._cardAction(card, b.id)
                end
            end
        end
    end)

    canvas:show(0.15)
    if kind == "headsUp" then
        card.hideTimer = hs.timer.doAfter(config.headsUpSeconds, function() closeCard(event.id) end)
    else
        local limit = event.start + config.startCardMinutes * 60 - t
        card.hideTimer = hs.timer.doAfter(math.max(limit, 30), function() closeCard(event.id) end)
        -- one chime per start, even if several meetings start together
        if config.sound and (t - (state.lastSoundAt or 0)) >= 1 then
            state.lastSoundAt = t
            pcall(function()
                local sound = hs.sound.getByName(config.sound)
                if sound then sound:play() end
            end)
        end
    end
    state.cards[event.id] = card
    return card
end

closeCard = function(id)
    local card = state.cards[id]
    if not card then return end
    card.hideTimer = cancelTimer(card.hideTimer)
    pcall(function() card.canvas:delete(0.15) end)
    state.cards[id] = nil
end

-- Refresh the live parts of open cards (the "IN 4 MIN" header).
local function updateCards()
    local t = now()
    for _, card in pairs(state.cards) do
        local index = elementIndex(card.canvas, "header")
        if index then pcall(function() card.canvas:elementAttribute(index, "text", headerText(cardHeader(card, t), 11)) end) end
    end
end

local function nextSlot()
    local used = {}
    for _, card in pairs(state.cards) do used[card.slot] = true end
    local slot = 1
    while used[slot] do slot = slot + 1 end
    return slot
end

--------------------------------------------------------------------------------
-- Menu bar
--------------------------------------------------------------------------------

local iconImage
local function menubarIcon()
    if iconImage ~= nil then return iconImage or nil end
    local ok, image = pcall(function()
        local c = hs.canvas.new({ x = 0, y = 0, w = 18, h = 18 })
        local black = { black = 1, alpha = 1 }
        c:appendElements({
            type = "rectangle", action = "stroke", strokeColor = black, strokeWidth = 1.5,
            roundedRectRadii = { xRadius = 3, yRadius = 3 }, frame = { x = 2.75, y = 3.75, w = 12.5, h = 11.5 },
        }, {
            type = "rectangle", action = "fill", fillColor = black, frame = { x = 2.75, y = 3.75, w = 12.5, h = 3.5 },
            roundedRectRadii = { xRadius = 2, yRadius = 2 },
        }, {
            type = "rectangle", action = "fill", fillColor = black, frame = { x = 5.5, y = 2, w = 1.5, h = 3.5 },
        }, {
            type = "rectangle", action = "fill", fillColor = black, frame = { x = 11, y = 2, w = 1.5, h = 3.5 },
        }, {
            type = "circle", action = "fill", fillColor = black, center = { x = 9, y = 11.25 }, radius = 1.6,
        })
        local img = c:imageFromCanvas()
        c:delete()
        return img
    end)
    iconImage = (ok and image) or false
    return iconImage or nil
end

local function updateMenubar()
    if not state.menubar then return end
    local text
    if state.status == "ok" then
        text = menubarText(state.events, now(), config, state.uses24h)
    elseif state.status == "building" then
        text = "Setting up…"
    elseif state.status == "denied" or state.status == "error" then
        text = "⚠︎"
    end
    pcall(function() state.menubar:setTitle(text) end)
    pcall(function()
        state.menubar:setTooltip(state.message or "Meetings")
    end)
end

local function agoText(t)
    if not t then return "never" end
    local s = now() - t
    if s < 60 then return "just now" end
    return duration(s) .. " ago"
end

local dotImage
local function limeDot()
    if dotImage ~= nil then return dotImage or nil end
    local ok, image = pcall(function()
        local c = hs.canvas.new({ x = 0, y = 0, w = 12, h = 12 })
        c:appendElements({ type = "circle", action = "fill", fillColor = CARD.lime, center = { x = 6, y = 6 }, radius = 4 })
        local img = c:imageFromCanvas()
        c:delete()
        return img
    end)
    dotImage = (ok and image) or false
    return dotImage or nil
end

local function eventMenuItem(e, t, withDay)
    local when = timeRange(e.start, e["end"], state.uses24h)
    if withDay then when = date("%a ", e.start) .. when end
    local title = when .. "   " .. truncate(e.title, 48)
    if e.join then title = title .. "   · " .. e.join.service end
    local item = { title = title }
    if e["end"] <= t then
        item.disabled = true
    elseif e.start <= t then
        item.state = "on" -- in progress: a lime dot in the menu's check column
        item.onStateImage = limeDot()
    end
    if not item.disabled then
        if e.join then
            item.fn = function() openMeeting(e) end
            item.tooltip = "Join " .. e.title
        else
            item.fn = function() hs.application.launchOrFocus("Calendar") end
            item.tooltip = "Open Calendar"
        end
    end
    return item
end

local function buildMenu()
    local t = now()
    local items = {}
    local today, tomorrow = startOfDay(t), startOfDay(t) + 86400

    if state.status == "denied" then
        items[#items + 1] = { title = "Calendar access is needed to show meetings", disabled = true }
        items[#items + 1] = { title = "Allow Calendar Access…", fn = function() hs.urlevent.openURL(PRIVACY_URL) end }
        items[#items + 1] = { title = "-" }
    elseif state.status == "error" then
        items[#items + 1] = { title = state.message or "Something went wrong", disabled = true }
        items[#items + 1] = { title = "-" }
    elseif state.status == "building" or state.status == "starting" then
        items[#items + 1] = { title = "Setting up calendar access…", disabled = true }
        items[#items + 1] = { title = "-" }
    end

    local join = joinTarget(state.events, t, config)
    if join then
        local hint = state.joinHotkeyText and ("   " .. state.joinHotkeyText) or ""
        items[#items + 1] = { title = "Join " .. truncate(join.title, 40) .. hint, fn = function() openMeeting(join) end }
        items[#items + 1] = { title = "-" }
    end

    if state.status == "ok" then
        local function section(label, from, to, max)
            local list = {}
            for _, e in ipairs(state.events) do
                if e.start >= from and e.start < to then list[#list + 1] = e end
            end
            local allDay = {}
            for _, e in ipairs(state.allDay) do
                if e.start < to and e["end"] > from then allDay[#allDay + 1] = e.title end
            end
            items[#items + 1] = { title = label, disabled = true }
            if #allDay > 0 then
                items[#items + 1] = { title = "All day: " .. truncate(table.concat(allDay, ", "), 60), disabled = true }
            end
            if #list == 0 then
                items[#items + 1] = { title = "No meetings", disabled = true }
            end
            for i, e in ipairs(list) do
                if max and i > max then
                    items[#items + 1] = { title = string.format("+ %d more", #list - max), disabled = true }
                    break
                end
                items[#items + 1] = eventMenuItem(e, t)
                if e["end"] > t then
                    for _, doc in ipairs(e.docs or {}) do
                        items[#items + 1] = { title = "        ↗ " .. truncate(docLabel(doc), 48), indent = 1,
                            fn = function() openDoc(doc) end, tooltip = doc.url }
                    end
                end
            end
        end
        section("Today · " .. dayLabel(t), today, tomorrow)
        items[#items + 1] = { title = "-" }
        section("Tomorrow · " .. dayLabel(tomorrow), tomorrow, tomorrow + 86400, 4)
        items[#items + 1] = { title = "-" }

        -- The next few meetings after tomorrow, so a quiet day still shows what's ahead.
        local later = {}
        for _, e in ipairs(state.events) do
            if e.isMeeting and e.start >= tomorrow + 86400 and #later < 3 then later[#later + 1] = e end
        end
        if #later > 0 then
            items[#items + 1] = { title = "Later this week", disabled = true }
            for _, e in ipairs(later) do items[#items + 1] = eventMenuItem(e, t, true) end
            items[#items + 1] = { title = "-" }
        end
    end

    items[#items + 1] = { title = "Open Calendar", fn = function() hs.application.launchOrFocus("Calendar") end }
    items[#items + 1] = { title = "Refresh", fn = function() obj:refresh() end }
    items[#items + 1] = { title = "Updated " .. agoText(state.updatedAt), disabled = true }
    return items
end

--------------------------------------------------------------------------------
-- Scheduling
--------------------------------------------------------------------------------

local scheduleAlerts

local function fireDueAlerts()
    local t = now()
    local plan = alertPlan(state.events, config, state.shown, state.dismissed, state.snoozedUntil)
    for _, item in ipairs(plan) do
        if item.at <= t and t < item.deadline then
            local e = item.event
            state.shown[e.id .. ":" .. item.kind] = true
            if item.kind == "start" then state.snoozedUntil[e.id] = nil end
            closeCard(e.id) -- a start card replaces the heads-up
            showCard(item.kind, e, nextSlot())
        elseif item.deadline <= t then
            state.shown[item.event.id .. ":" .. item.kind] = true -- missed (asleep/reloaded): skip
            if item.kind == "start" then state.snoozedUntil[item.event.id] = nil end
        end
    end
end

scheduleAlerts = function()
    state.alertTimer = cancelTimer(state.alertTimer)
    fireDueAlerts()
    local t = now()
    local plan = alertPlan(state.events, config, state.shown, state.dismissed, state.snoozedUntil)
    for _, item in ipairs(plan) do
        if item.at > t then
            state.alertTimer = hs.timer.doAfter(item.at - t, scheduleAlerts)
            return
        end
    end
end

-- Menu bar countdown and card headers tick on minute boundaries.
local function scheduleTick()
    state.tickTimer = cancelTimer(state.tickTimer)
    local t = now()
    local wait = 60 - (t % 60) + 0.2
    state.tickTimer = hs.timer.doAfter(wait, function()
        updateMenubar()
        updateCards()
        scheduleTick()
    end)
end

--- Handle a card button: join, snooze or dismiss.
function obj._cardAction(card, action)
    local e = card.event
    closeCard(e.id)
    if e.preview then return end -- sample cards from :preview() just close
    if action == "join" then
        openMeeting(e)
    elseif action == "snooze" then
        state.snoozedUntil[e.id] = now() + config.snoozeSeconds
    elseif action == "dismiss" and card.kind == "start" then
        state.dismissed[e.id] = true
    end
    scheduleAlerts()
end

--------------------------------------------------------------------------------
-- Calendar helper (build + run)
--------------------------------------------------------------------------------

local function supportDir() return obj.supportDir or (os.getenv("HOME") .. "/Library/Application Support/Hammerspoon/Meetings") end
local function helperApp() return supportDir() .. "/MeetingsHelper.app" end

local INFO_PLIST = [[<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key><string>]] .. HELPER_BUNDLE_ID .. [[</string>
    <key>CFBundleName</key><string>Hammerspoon Meetings</string>
    <key>CFBundleDisplayName</key><string>Hammerspoon Meetings</string>
    <key>CFBundleExecutable</key><string>MeetingsHelper</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>1.0</string>
    <key>LSUIElement</key><true/>
    <key>LSMinimumSystemVersion</key><string>12.0</string>
    <key>NSCalendarsUsageDescription</key><string>Shows your upcoming meetings in Hammerspoon: a menu bar countdown, reminders and one-click join.</string>
    <key>NSCalendarsFullAccessUsageDescription</key><string>Shows your upcoming meetings in Hammerspoon: a menu bar countdown, reminders and one-click join.</string>
</dict>
</plist>
]]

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
    updateMenubar()
end

--- Build the helper app if it's missing or its source changed; callback(ok).
local function ensureHelper(callback)
    local source = readFile(HELPER_SOURCE)
    if not source then
        setStatus("error", "MeetingsHelper.swift is missing from the spoon")
        return callback(false)
    end
    local app = helperApp()
    local stamp = hs.hash.SHA256(source .. INFO_PLIST)
    if readFile(app .. "/Contents/Resources/source.sha256") == stamp then return callback(true) end

    setStatus("building", "Building the calendar helper (first run only)…")
    log("Building " .. app)
    run("/bin/mkdir", { "-p", app .. "/Contents/MacOS", app .. "/Contents/Resources" }, function(ok, out)
        if not ok then
            setStatus("error", "Could not create " .. app .. ": " .. out)
            return callback(false)
        end
        writeFile(app .. "/Contents/Info.plist", INFO_PLIST)
        run("/usr/bin/xcrun", { "swiftc", "-O", "-swift-version", "5", "-suppress-warnings", "-framework", "EventKit",
            "-o", app .. "/Contents/MacOS/MeetingsHelper", HELPER_SOURCE }, function(built, output)
            if not built then
                obj.logger.e("Helper build failed: " .. output)
                setStatus("error", "Couldn't build the calendar helper. Install Xcode Command Line Tools: xcode-select --install")
                return callback(false)
            end
            run("/usr/bin/codesign", { "--force", "--sign", "-", app }, function(signed, signOutput)
                if not signed then
                    setStatus("error", "Couldn't sign the calendar helper: " .. signOutput)
                    return callback(false)
                end
                writeFile(app .. "/Contents/Resources/source.sha256", stamp)
                state.justBuilt = true
                callback(true)
            end)
        end)
    end)
end

--- Read calendars through the helper and update everything.
local readCalendars
readCalendars = function()
    local t = now()
    local from, to = startOfDay(t), startOfDay(t) + 8 * 86400 -- today + the coming week
    local out = supportDir() .. "/events.json"
    os.remove(out)
    -- `open` launches the helper as its own app, so macOS attributes calendar access
    -- (and the permission prompt) to it rather than to Hammerspoon.
    run("/usr/bin/open", { "-g", "-j", "-n", "-W", helperApp(), "--args",
        "--from", tostring(math.floor(from)), "--to", tostring(math.floor(to)), "--out", out }, function(_, output)
      -- `open -W` can return before the helper is done (it fails to wait on an app
      -- that quits this fast: "Unable to block on application"), so wait for the
      -- helper's file (written atomically) rather than reading it right away.
      local deadline = now() + 20
      local function collect()
        state.waitTimer = nil
        local raw = readFile(out)
        if (not raw or raw == "") and now() < deadline and state.started then
            state.waitTimer = hs.timer.doAfter(0.1, collect)
            return
        end
        state.refreshing = false
        local ok, data = pcall(hs.json.decode, raw or "")
        if not (ok and type(data) == "table") then
            setStatus("error", "The calendar helper didn't answer" .. (output ~= "" and (": " .. output) or ""))
            return
        end
        state.uses24h = data.uses24h ~= false
        -- A rebuilt helper is a new app to macOS privacy controls (its code signature
        -- changed), so a permission given to the old build reads as "denied" without
        -- a prompt. Reset only the helper's own stale entry, once, so macOS asks again.
        if data.status == "denied" and state.justBuilt and not state.resetTried then
            state.resetTried = true
            log("Calendar access belonged to the previous helper build; asking again")
            setStatus("building", "Asking for calendar access for the updated helper…")
            run("/usr/bin/tccutil", { "reset", "Calendar", HELPER_BUNDLE_ID }, function()
                state.refreshing = true
                readCalendars()
            end)
            return
        end
        if data.status ~= "ok" then
            setStatus(data.status == "pending" and "building" or "denied", data.message)
            return
        end
        state.justBuilt, state.resetTried = false, false
        state.events, state.allDay = normalize(data, config)
        state.updatedAt = now()
        setStatus("ok", nil)
        scheduleAlerts()
      end
      collect()
    end)
end

--- Re-read the calendar now (also runs every refreshInterval and on wake).
function obj:refresh()
    if not state.started or state.refreshing then return self end
    state.refreshing = true
    ensureHelper(function(ok)
        if ok then readCalendars() else state.refreshing = false end
    end)
    return self
end

--------------------------------------------------------------------------------
-- Spoon API
--------------------------------------------------------------------------------

function obj:init()
    return self
end

function obj:start()
    if state.started then self:stop() end
    config = {}
    for _, key in ipairs(OPTIONS) do
        local value = self[key]
        if value == nil then value = DEFAULTS[key] end
        config[key] = value
    end
    config.refreshInterval = math.max(30, num(config.refreshInterval, DEFAULTS.refreshInterval))
    config.headsUpMinutes = math.max(0, num(config.headsUpMinutes, DEFAULTS.headsUpMinutes))
    config.titleMaxLength = math.max(6, num(config.titleMaxLength, DEFAULTS.titleMaxLength))

    state.zoomInstalled = hs.application.pathForBundleID(ZOOM_BUNDLE_ID) ~= nil
    state.teamsInstalled = false
    for _, id in ipairs(TEAMS_BUNDLE_IDS) do
        if hs.application.pathForBundleID(id) then state.teamsInstalled = true end
    end

    state.started = true
    state.status = "starting"
    if config.menubar then
        state.menubar = hs.menubar.new()
        local icon = menubarIcon()
        if icon then state.menubar:setIcon(icon, true) end
        state.menubar:setMenu(buildMenu)
    end
    updateMenubar()

    state.refreshTimer = hs.timer.doEvery(config.refreshInterval, function() obj:refresh() end)
    state.wakeWatcher = hs.caffeinate.watcher.new(function(event)
        local w = hs.caffeinate.watcher
        if event == w.systemDidWake or event == w.screensDidUnlock or event == w.screensDidWake then
            obj:refresh()
            scheduleTick()
        end
    end)
    state.wakeWatcher:start()
    scheduleTick()
    self:refresh()
    return self
end

function obj:stop()
    state.refreshTimer = cancelTimer(state.refreshTimer)
    state.alertTimer = cancelTimer(state.alertTimer)
    state.tickTimer = cancelTimer(state.tickTimer)
    state.waitTimer = cancelTimer(state.waitTimer)
    if state.wakeWatcher then pcall(function() state.wakeWatcher:stop() end) end
    state.wakeWatcher = nil
    for id in pairs(state.cards) do closeCard(id) end
    if state.menubar then pcall(function() state.menubar:delete() end) end
    state.menubar = nil
    state.started = false
    state.refreshing = false
    return self
end

--- Join the current meeting, or the next one starting within joinWindowMinutes.
function obj:joinMeeting()
    local target = state.events and joinTarget(state.events, now(), config or DEFAULTS)
    if target then
        closeCard(target.id)
        openMeeting(target)
        return self
    end
    local upcoming = nextMeeting(state.events or {}, now())
    hs.alert.show(upcoming and string.format("No meeting to join yet. Next: %s at %s", upcoming.title,
        clockTime(upcoming.start, state.uses24h)) or "No meeting to join", 2)
    return self
end

--- Show sample cards (a heads-up and a start card) to see how reminders look.
--- Their buttons just close them.
function obj:preview()
    if not config then return self end
    local t = now()
    local sample = {
        preview = true, title = "Weekly product sync", attendees = 6, color = "#1A73E8",
        join = { url = "https://meet.google.com/abc-defg-hij", service = "Google Meet" },
        location = "Conference room 3",
    }
    local headsUp = setmetatable({ id = "preview-headsup", start = t + config.headsUpMinutes * 60, ["end"] = t + 35 * 60 }, { __index = sample })
    local starting = setmetatable({ id = "preview-start", start = t, ["end"] = t + 1800, title = "1:1 with Alex",
        attendees = 2, location = false, color = "#C6F03C",
        join = { url = "https://us02web.zoom.us/j/123", service = "Zoom" },
        docs = { { url = "https://docs.google.com/spreadsheets/d/x", title = "Standup sheet", kind = "Google Sheet" } } },
        { __index = sample })
    closeCard(headsUp.id)
    closeCard(starting.id)
    showCard("headsUp", headsUp, nextSlot())
    showCard("start", starting, nextSlot())
    return self
end

--- Show today's agenda (the menu bar menu) under the menu bar item.
function obj:showAgenda()
    if not state.menubar then return self end
    local ok, frame = pcall(function() return state.menubar:frame() end)
    if ok and frame then state.menubar:popupMenu({ x = frame.x, y = frame.y + frame.h }) end
    return self
end

local MOD_GLYPHS = { cmd = "⌘", alt = "⌥", ctrl = "⌃", shift = "⇧" }

--- Bind hotkeys: join = { mods, key } (join the current/next meeting),
--- agenda = { mods, key } (open the agenda menu). Rebinding replaces old bindings.
function obj:bindHotkeys(mapping)
    for _, hotkey in ipairs(state.hotkeys) do pcall(function() hotkey:delete() end) end
    state.hotkeys = {}
    state.joinHotkeyText = nil
    mapping = mapping or {}
    if mapping.join then
        local mods = normalizeMods(mapping.join[1])
        state.hotkeys[#state.hotkeys + 1] = hs.hotkey.bind(mods, mapping.join[2], function() self:joinMeeting() end)
        local glyphs = ""
        for _, name in ipairs({ "ctrl", "alt", "shift", "cmd" }) do
            for _, m in ipairs(mods) do if m == name then glyphs = glyphs .. MOD_GLYPHS[name] end end
        end
        state.joinHotkeyText = glyphs .. tostring(mapping.join[2]):upper()
    end
    if mapping.agenda then
        state.hotkeys[#state.hotkeys + 1] = hs.hotkey.bind(normalizeMods(mapping.agenda[1]), mapping.agenda[2],
            function() self:showAgenda() end)
    end
    return self
end

-- Exposed for tests.
obj._internal = {
    findJoinLink = findJoinLink, findDocs = findDocs, launchURL = launchURL, normalize = normalize, menubarText = menubarText,
    alertPlan = alertPlan, joinTarget = joinTarget, duration = duration, spelled = spelled, clockTime = clockTime,
    timeRange = timeRange, state = state, buildMenu = buildMenu, defaults = DEFAULTS, showCard = showCard,
    closeCard = function(id) closeCard(id) end,
}

-- Public configuration (set before :start(); see DEFAULTS above for meanings)
for key, value in pairs(DEFAULTS) do obj[key] = value end

return obj
