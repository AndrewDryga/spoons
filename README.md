# Hammerspoon Spoons

[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](https://opensource.org/licenses/MIT)
[![Test](https://github.com/AndrewDryga/spoons/actions/workflows/test.yml/badge.svg)](https://github.com/AndrewDryga/spoons/actions/workflows/test.yml)
[![Hammerspoon](https://img.shields.io/badge/Hammerspoon-1.1+-blue.svg)](http://www.hammerspoon.org/)
[![macOS](https://img.shields.io/badge/macOS-15-green.svg)](https://www.apple.com/macos/)

[Hammerspoon](http://www.hammerspoon.org/) Spoons for macOS: keyboard-driven window
control, meeting reminders with one-key join, and desk lighting that follows your
keyboard. Each spoon is self-contained, so install only the ones you want.

Warning! Large chunks of this repo (especially documentation) are vibe-coded, so don't be surprised if you find some crazy stuff.

## 🎯 Features

### Spoons

**Window Management:**

1. **[WindowQuickJump](#windowquickjump)** - Jump to any window instantly with visual badges
2. **[WindowCycle](#windowcycle)** - Cycle through windows and spaces seamlessly
3. **[WindowManager](#windowmanager)** - Advanced tiling and fullscreen layout management
4. **[ShowKeyPresses](#showkeypresses)** - Visualize keystrokes as overlay pills

**Calendar:**

5. **[Meetings](#meetings)** - Never miss a meeting: menu bar countdown, reminder cards and one-key Join

**Desk:**

6. **[DeskLights](#desklights)** - A Razer Chroma mouse mat that follows your Dygma keyboard's layer colors and lights up for notifications

## 📦 Installation

### Method 1: Direct Download

Download the Spoons directly:
- [WindowQuickJump.spoon.zip](https://github.com/AndrewDryga/spoons/releases/latest/download/WindowQuickJump.spoon.zip)
- [WindowCycle.spoon.zip](https://github.com/AndrewDryga/spoons/releases/latest/download/WindowCycle.spoon.zip)
- [WindowManager.spoon.zip](https://github.com/AndrewDryga/spoons/releases/latest/download/WindowManager.spoon.zip)
- [ShowKeyPresses.spoon.zip](https://github.com/AndrewDryga/spoons/releases/latest/download/ShowKeyPresses.spoon.zip)
- [Meetings.spoon.zip](https://github.com/AndrewDryga/spoons/releases/latest/download/Meetings.spoon.zip)
- [DeskLights.spoon.zip](https://github.com/AndrewDryga/spoons/releases/latest/download/DeskLights.spoon.zip)

Double-click the downloaded `.spoon.zip` files to install.

### Method 2: Git Clone

```bash
git clone https://github.com/AndrewDryga/spoons.git
cd spoons
cp -r Spoons/*.spoon ~/.hammerspoon/Spoons/
```

### Method 3: Manual Installation

1. Download this repository as ZIP
2. Extract and copy the `.spoon` folders to `~/.hammerspoon/Spoons/`

## 🚀 Quick Start

Add the spoons you want to your `~/.hammerspoon/init.lua`:

```lua
-- WindowQuickJump: Cmd+Alt+J labels every window; type a label to jump to it
hs.loadSpoon("WindowQuickJump")
spoon.WindowQuickJump:bindHotkeys({ toggle = {{"cmd", "alt"}, "j"} }):start()

-- WindowCycle: Cmd+Alt+Left/Right walks through windows, then on to the next Space
hs.loadSpoon("WindowCycle")
spoon.WindowCycle:bindHotkeys({
    prev = {{"cmd", "alt"}, "left"},
    next = {{"cmd", "alt"}, "right"},
}):start()

-- ShowKeyPresses: Ctrl+Alt+Cmd+K turns the keystroke overlay on and off
hs.loadSpoon("ShowKeyPresses")
spoon.ShowKeyPresses:bindHotkeys({ toggle = {{"ctrl", "alt", "cmd"}, "k"} })

-- Meetings: menu bar countdown and reminder cards; Alt+Cmd+M joins the meeting
hs.loadSpoon("Meetings")
spoon.Meetings:bindHotkeys({
    join   = {{"alt", "cmd"}, "m"},
    agenda = {{"alt", "cmd"}, "a"},
}):start()

-- DeskLights: a Razer Chroma mat in your Dygma Defy's layer colors
hs.loadSpoon("DeskLights")
spoon.DeskLights:start()

-- WindowManager: layouts per display (see its section for the configuration)
hs.loadSpoon("WindowManager")
spoon.WindowManager:configure({
    -- Your layout configuration here
}):start()
```

Every spoon follows the standard Spoon API (`:start()`, `:stop()`,
`:bindHotkeys(mapping)`); set options before `:start()`. Each section below lists
them all.

## WindowQuickJump
https://github.com/user-attachments/assets/c9dde70d-4db0-4527-899e-182f6598ff78

Jump to any window, on any display, by typing the label shown on it.

### Features
- **Home-row labels** (`A S D F…`); with more windows than keys, labels become two
  letters (`LA`, `LS`…). No label is ever the start of another, so there's no waiting
- **Every display**, the focused one first (it always gets the shortest labels)
- **Crafted badges**: a lime keycap with concentric corners, text centered from real
  font metrics and snapped to the pixel grid, a hairline lime ring and a soft shadow, so
  labels read on dark terminals and white pages alike; the focused window's badge is blue
- **Live window list** read from the window server, so it never misses or mislabels a window
- **Dark mode support** with automatic theme detection

### Configuration

```lua
hs.loadSpoon("WindowQuickJump")

-- Customize (optional)
spoon.WindowQuickJump.hintChars = "asdfghjkl"  -- Label keys, best first ("123456789abcdefghijklmnopqrstuvwxyz" = pre-2.0 style)
spoon.WindowQuickJump.allScreens = true        -- Label every display (false = focused display only)
spoon.WindowQuickJump.maxWindows = 35          -- Maximum windows to label
spoon.WindowQuickJump.badgeBorderWidth = 1     -- Accent ring width in points (0 = none)
spoon.WindowQuickJump.badgeSize = 30           -- Badge height (the keycap is inset 3pt inside it)
spoon.WindowQuickJump.badgeFontSize = 15       -- Font size
spoon.WindowQuickJump.titleMaxWidth = 440      -- Max title width
spoon.WindowQuickJump.badgePadding = 6         -- Edge padding

-- Bind hotkey
spoon.WindowQuickJump:bindHotkeys({
    toggle = {{"cmd", "alt"}, "j"}
})

spoon.WindowQuickJump:start()
```

### Usage
1. Press your hotkey (e.g., `Cmd+Alt+J`)
2. Type the label shown on the window you want (two-letter labels dim the
   others after the first letter; `Backspace` undoes a letter)
3. `Escape` or the hotkey again cancels. Any other key also cancels and is passed
   through; shortcuts like `Cmd+A` never trigger a jump

You can also open the labels from code with `spoon.WindowQuickJump:toggle()`.

## WindowCycle
https://github.com/user-attachments/assets/8c33d27c-ca43-430a-9578-0e21dd883bfa

Cycle through windows on the current space with automatic space switching at boundaries.

### Features
- **Smart ordering** based on window position (left-to-right, top-to-bottom)
- **Space wrapping** automatically moves to adjacent spaces
- **Non-blocking Space hops** keep Hammerspoon responsive while switching (see below)
- **Debounced input** prevents accidental rapid switching
- **Window filtering** skips minimized and hidden windows

### Configuration

```lua
hs.loadSpoon("WindowCycle")

-- Customize timing (optional)
spoon.WindowCycle.debounceMs = 70        -- Throttle window (ms): first press is instant, repeats are rate-limited
spoon.WindowCycle.spaceHopDelay = 0      -- Min settle floor after a Space hop (s); 0 = fully event-driven
spoon.WindowCycle.fastSpaceSwitch = true     -- false = use hs.spaces.gotoSpace (blocks ~0.5 s per hop)
spoon.WindowCycle.missionControlSettle = 0.35 -- s Mission Control needs to finish opening before a click

-- Bind hotkeys
spoon.WindowCycle:bindHotkeys({
    prev = {{"cmd", "alt"}, "left"},
    next = {{"cmd", "alt"}, "right"}
})

spoon.WindowCycle:start()
```

### How Space hops work

macOS has no public API for switching Spaces, so Hammerspoon's `hs.spaces.gotoSpace`
opens Mission Control and clicks the target desktop. It also busy-waits a fixed 0.3 s
on Hammerspoon's main thread first, so hotkeys, event taps and timers all freeze for
about half a second per hop. WindowCycle and WindowManager make the same click from
timers instead (`shared/spaces.lua`). Measured on macOS 15, a hop lands at ~600 ms
instead of ~800 ms, and Hammerspoon is blocked for at most ~100 ms.

Mission Control ignores clicks until its opening animation has finished, and nothing
observable marks that moment, so the click waits until `missionControlSettle` seconds
have passed since opening. If a click is still ignored (on a slower Mac, say), the hop
falls back to `hs.spaces.gotoSpace` and logs it at debug level. If that keeps
happening, raise the value.

### Alt-Tab Style Example

```lua
-- Windows/Linux-style Alt-Tab
spoon.WindowCycle:bindHotkeys({
    next = {{"alt"}, "tab"},
    prev = {{"alt", "shift"}, "tab"}
})
```

## ShowKeyPresses

Lightweight keystroke visualizer. Shows typed characters, modifier-only presses, and special keys as floating "pills" overlay.

It's useful for demos, video recordings, and live streams where you want to show which hotkeys you have pressed.

### Features
- Observe-only event tap (never intercepts keystrokes)
- Held keys are shown once (auto-repeat is hidden); quick repeated presses show as `×N`
- Show all keys or shortcuts-only
- Modifier-only display (⌘ ⌥ ⌃ ⇧)
- Fade-out with TTL, multiple pills with spacing
- Customizable fonts, colors, and position

### Configuration

```lua
hs.loadSpoon("ShowKeyPresses")

-- Configure without starting, and toggle it with a hotkey (flashes "Key overlay on/off")
spoon.ShowKeyPresses:configure({
    showText = true,               -- show letters/digits; set false to show only shortcuts/specials
    position = "center",           -- "center" | "bottomcenter" | "topcenter"
    fontSize = 26,
    maxPills = 2,
    pillBg = { white = 0, alpha = 0.72 },
}):bindHotkeys({
    toggle = {{"ctrl", "alt", "cmd"}, "k"}
})

-- Or control it from code: :start() / :stop() / :toggle() / :isRunning()
```

## WindowManager
https://github.com/user-attachments/assets/90546dfa-cc64-44e8-9f02-777a0120c53e

An advanced window manager with deterministic tiling layouts and full-screen Space management.

It lets you define a layout for your applications (including full-screen Spaces) and, with one click, rearrange them and switch focus. Layouts can be defined per monitor.

This is especially useful if you work on a laptop and also connect to an external display; rearranging the workspace is annoying in those situations. It’s also great for quickly jumping to your favorite app with a consistent hotkey while keeping others within eyes’ reach.

This Spoon works around macOS limitations by hopping between Spaces and maintaining a window cache.

### Features
- **Per-screen layouts** with automatic profile switching
- **Tile-based layouts** with customizable tile definitions
- **Fullscreen management** with deterministic space ordering
- **App auto-launch** ensures required apps are running
- **Layout hotkeys** for quick layout switching
- **Proportional grids** so one profile fits the screen's real usable area (Dock and menu bar included)
- **Capture** the current arrangement as a ready-to-paste layout

### Configuration

```lua
hs.loadSpoon("WindowManager")

spoon.WindowManager:configure({
    debug = false,
    notifications = true,

    -- Show an on-screen alert when a configured app's bundle ID can't be found
    -- (e.g. an app update renamed it). Reported once per bundle ID per session,
    -- with a suggested replacement. Set to false to log to the console only.
    alert_on_config_error = true,

    -- Profile used only when no other connected screen has one, so an external
    -- monitor's profile wins even while the laptop display is the primary one.
    defaultScreenName = "Built-in Retina Display",

    -- Switch Spaces without blocking Hammerspoon (see "How Space hops work" under
    -- WindowCycle). false = hs.spaces.gotoSpace. Raise the settle time if switches
    -- fall back to it.
    fast_space_switch = true,
    mission_control_settle = 0.35,

    profiles = {
        ["Built-in Retina Display"] = {
            -- Define reusable tiles for this screen
            tiles = {
                left = { anchor = "left", wPct = 0.5, hPct = 1 },
                right = { anchor = "right", wPct = 0.5, hPct = 1 },
                topleft = { anchor = "topleft", wPct = 0.5, hPct = 0.5 },
                topright = { anchor = "topright", wPct = 0.5, hPct = 0.5 },
                bottomleft = { anchor = "bottomleft", wPct = 0.5, hPct = 0.5 },
                bottomright = { anchor = "bottomright", wPct = 0.5, hPct = 0.5 }
            },

            layouts = {
                {
                    name = "Development",
                    hotkey = { mods = {"cmd", "alt"}, key = "1" },
                    space_layouts = {
                        -- Space 1: Tiled windows
                        [1] = {
                            left = "com.googlecode.iterm2",
                            right = "com.microsoft.VSCode"
                        },
                        -- Space 2+: Fullscreen windows
                        [2] = { "com.google.Chrome" },
                        [3] = { "com.tinyspeck.slackmacgap" }
                    },
                    focusApp = "com.microsoft.VSCode"
                },
                {
                    name = "Communication",
                    hotkey = { mods = {"cmd", "alt"}, key = "2" },
                    space_layouts = {
                        [1] = {
                            left = "com.tinyspeck.slackmacgap",
                            topright = "com.apple.mail",
                            bottomright = "com.apple.iCal"
                        }
                    }
                }
            }
        }
    }
})

spoon.WindowManager:start()
```

### Tile Definitions

Tiles are always relative to the screen's usable area (without the menu bar and Dock).
A tile is one of:

- **Grid cell** (recommended): give the profile a `grid` and refer to cells. Columns
  and rows are weights; gaps are fixed pixels. Cells always fill the usable area
  exactly, so the same profile works on any monitor and follows Dock changes.

  ```lua
  local PHI = (1 + math.sqrt(5)) / 2
  ["LG ULTRAGEAR+"] = {
      grid = { columns = { 1, PHI, 1 }, rows = { PHI, 1 }, gap = { x = 4, y = 2 } },
      tiles = {
          ["Center"]      = { col = 2 },          -- omit `row` to span all rows
          ["Top Left"]    = { col = 1, row = 1 },
          ["Bottom Left"] = { col = 1, row = 2 },
          ["Wide Top"]    = { col = 1, colSpan = 2, row = 1 },
      },
  }
  ```
- **Fractional rectangle**: `{ xPct = 0.25, yPct = 0, wPct = 0.5, hPct = 1 }`
- **Anchored**: an `anchor` ("top-left", "top", "top-right", "left", "center", "right",
  "bottom-left", "bottom", "bottom-right") with `wPct`/`hPct` (0.0 to 1.0) or
  absolute `w`/`h` in pixels

`spoon.WindowManager:tileFrames()` returns the frame each tile gets right now.

### Capturing a Layout

Arrange your windows, then capture them as a layout instead of writing it by hand:

```lua
spoon.WindowManager:bindHotkeys({
    capture = {{"alt", "cmd"}, ";"},  -- or call spoon.WindowManager:captureLayout()
})
```

The capture puts each app in the tile any of its windows fills and lists fullscreen
Spaces in order. It copies ready-to-paste Lua to the clipboard and prints it to the
console. Apps with no window in a tile (a floating utility, a stray Finder window) stay
out of the layout: they're listed as commented-out lines, each with a proposed
fractional tile, so you can opt in by uncommenting. It never switches Spaces:
fullscreen Spaces come from WindowManager's Space cache, and one that was never
scanned is marked in the output.

### Space Layouts

- **Space 1** (index `[1]`): Used for tiled windows, maps tile names to bundle IDs
- **Spaces 2+** (indices `[2]`, `[3]`, etc.): Used for fullscreen windows, arrays of bundle IDs
- Bundle IDs can be strings or arrays for multiple apps in the same tile/space

### Bundle Identifiers

Find app bundle identifiers using:
```bash
osascript -e 'id of app "Safari"'
# Output: com.apple.Safari
```

**If an app stops being placed:** its bundle ID may have changed (app updates
occasionally rebrand them). WindowManager validates every configured bundle ID at
startup and reports missing ones once, suggesting a likely replacement from the
same vendor, e.g.:

```
[ERROR][wm] App not installed: bundle ID 'com.openai.chat' not found [layout config]
            -- the app may have changed its bundle ID; same vendor installed:
            'com.openai.codex' (ChatGPT)
```

Missing apps are skipped so the rest of the layout still applies.

## Meetings

Never miss a meeting, and join it with one key. Reads every calendar in macOS
Calendar (Google, iCloud, Exchange, ...), so there's no Google Cloud project, API
key or sign-in to set up.

### Features
- **Menu bar countdown**: `Standup · in 12m`, `● Standup · 18m left` while it runs,
  `Design review · 14:00` for later today; just an icon when your day is clear
- **Agenda menu**, a native macOS menu: today, tomorrow and the rest of the week in
  calendar colors. The meeting you can join now sits on top with **Join**; each
  meeting's submenu has its details, documents, **Copy Meeting Link** and
  **Show in Calendar**
- **Heads-up card** 5 minutes before, with **Join**; it hides itself after 20 seconds
- **Start card** with a soft chime, which stays until you **Join**, **Snooze** or
  **Dismiss** (up to 10 minutes)
- **One-key join** for the current meeting, or the next one starting within 15 minutes
- **Meeting documents** one click away: files attached in Google Calendar (a sheet the
  team fills in, Gemini notes), Docs/Sheets/Slides, Notion, Figma, Miro and similar links
  in the description, or your own links per meeting. They show as chips on the cards
  ("Standup sheet ↗") and under each meeting in the agenda
- **Every video service**: Google Meet, Zoom, Teams, Webex, Slack huddles, FaceTime,
  Whereby. Zoom and Teams open straight in their apps when installed
- **No noise**: skips all-day, declined and canceled events, and solo focus blocks
  (no other people and no meeting link)
- Catches up after sleep (a heads-up still shows if the meeting hasn't started) and
  shows on every Space, over fullscreen apps

### Configuration

```lua
hs.loadSpoon("Meetings")

-- Optional
spoon.Meetings.headsUpMinutes = 5           -- heads-up card this long before (0 = off)
spoon.Meetings.startCard = true             -- card when a meeting starts
spoon.Meetings.sound = "Glass"              -- chime at the start (false = silent)
spoon.Meetings.ignoreCalendars = { "Birthdays", "Holidays" }
spoon.Meetings.calendars = nil              -- or { "me@work.com" } for only these
spoon.Meetings.remindSoloEvents = false     -- also remind for events without people or a link
spoon.Meetings.browserBundleID = nil        -- e.g. "com.google.Chrome" for web links
spoon.Meetings.links = {                    -- extra documents for meetings whose title contains a key
    ["Daily Standup"] = { "https://docs.google.com/spreadsheets/d/..." },
}

spoon.Meetings:bindHotkeys({
    join   = {{"alt", "cmd"}, "m"},   -- join the current or next meeting
    agenda = {{"alt", "cmd"}, "a"},   -- open today's agenda
}):start()

spoon.Meetings:preview()             -- see how the cards look
```

### Setup

The first `:start()` builds a tiny helper app (about 30 seconds; requires Xcode
Command Line Tools: `xcode-select --install`) into
`~/Library/Application Support/Hammerspoon/Meetings`. macOS then asks once whether
**Hammerspoon Meetings** may access your calendar. If you said no, the menu offers
**Allow Calendar Access…**, which opens the right Privacy setting.

Why a helper: Hammerspoon itself can't ask for calendar access, so the helper reads
macOS Calendar (EventKit) on the spoon's behalf every 3 minutes, on wake, and when you
pick **Refresh**. When a spoon update changes the helper, macOS treats the rebuilt
helper as a new app, so the spoon asks for calendar access once more.

Google calendars shared with your account (a team calendar, for example) only reach
macOS Calendar after you tick them at
[calendar.google.com/calendar/syncselect](https://calendar.google.com/calendar/syncselect).

## DeskLights

Your Razer Chroma mouse mat, in sync with your Dygma Defy: the mat glows in the
underglow color of the keyboard's active layer and follows every layer switch. Your
scripts can also use it as a notification light.

### Features
- **Layer sync**: hold or lock a layer and the mat takes that layer's underglow color
  (the most used one, if a layer mixes several), dimmed along with the keyboard. The
  Defy announces each layer change (firmware 2.3+, the same signal Bazecor's Layer Lens
  uses), so nothing polls; older firmware is asked every 30 ms instead
- **Notifications**: `pulse`, `flash`, `chase` (a light running around the mat) or
  `solid`, for a while, for a few cycles or until cleared; the mat fades back after
- **Hands off the keyboard**: it is only ever listened to and asked questions (which
  colors the layers use), never told to change anything. While **Bazecor** is running
  the spoon doesn't touch the keyboard's serial port and re-reads the colors after you
  quit it; while **Razer Synapse** or **OpenRGB** is running it leaves the mat alone
- **Off with the screens**: the mat goes dark while the screens sleep
- Lighting presets you cycle with the keyboard's LED keys (rainbow, solid colors) aren't
  mirrored: the keyboard doesn't report what they show, so the mat keeps the layer color
- Costs Hammerspoon nothing: a small helper does all the device talking and sits idle
  between layer changes

Supported: Razer Strider Chroma, Dygma Defy (wired over USB).

### Configuration

```lua
hs.loadSpoon("DeskLights")

-- Optional
spoon.DeskLights.fade = 0.08                -- crossfade between colors, seconds (0 = instant)
spoon.DeskLights.layerDelay = 0.05          -- hold layer changes so the mat lands with the keyboard
spoon.DeskLights.brightness = 1.0           -- mat brightness, 0..1
spoon.DeskLights.saturation = 1.0           -- layer colors' saturation on the mat (lower = whiter)
spoon.DeskLights.layerColors = {            -- override layer colors (Bazecor numbering)
    [3] = "#FF0000",
    [4] = false,                            -- mat off on layer 4
}

spoon.DeskLights:start()

-- Tune while it runs (applies right away), e.g. from the Hammerspoon console:
spoon.DeskLights:configure({ layerDelay = 0.08 })
```

The keyboard's halves repaint their LEDs a little after the layer changes (the new
layer has to reach them over the cable or radio), so the mat waits `layerDelay` to land
with them. If the mat still changes first, raise it; if it trails, lower it.

The mat gets the keyboard's exact colors and underglow brightness, but its LEDs and
diffuser aren't the keyboard's, so the same color can look a bit different. Match them
by eye with `spoon.DeskLights:calibrate()`: ←/→ brightness, ↓/↑ saturation (lower looks
whiter, like the Defy's underglow), ⏎ keeps them and copies the line for your
`init.lua`, esc undoes.

### Notifications

```lua
-- Pulse red three times
spoon.DeskLights:notify({ color = "#FF3B30", effect = "pulse", count = 3 })

-- Chase until cleared, above other notifications
local id = spoon.DeskLights:notify({ color = "#FFFFFF", effect = "chase", priority = 10 })
spoon.DeskLights:clear(id)

-- Flash for 5 seconds, then do something
spoon.DeskLights:notify({ color = "#FFCC00", effect = "flash", duration = 5,
    onDone = function() print("done") end })

spoon.DeskLights:preview()                  -- see every effect once
```

### Setup

The first `:start()` builds a tiny helper (requires Xcode Command Line Tools:
`xcode-select --install`) into `~/Library/Application Support/Hammerspoon/DeskLights`.
Hammerspoon runs it, so it uses Hammerspoon's **Input Monitoring** permission to reach
the mat; if macOS blocks it, the spoon tells you where to allow it (then reload
Hammerspoon).

## 🔧 Advanced Usage

### Hyper Key Setup

If using Karabiner-Elements to map Caps Lock to Hyper (Cmd+Alt+Ctrl+Shift):

```lua
local hyper = {"cmd", "alt", "ctrl", "shift"}

spoon.WindowQuickJump:bindHotkeys({
    toggle = {hyper, "space"}
})

spoon.WindowCycle:bindHotkeys({
    prev = {hyper, "h"},
    next = {hyper, "l"}
})
```

### Debugging

Enable debug logging:

```lua
spoon.WindowQuickJump.logger.level = "debug" -- also logs how long each badge pass took
spoon.WindowCycle.logger.level = "debug"
spoon.Meetings.logger.level = "debug"        -- helper builds, joins and opened documents
spoon.DeskLights.logger.level = "debug"      -- devices found, colors read, helper messages
spoon.WindowManager:configure({ debug = true, --[[ ...rest of your config ]] })
```

For live inspection from a terminal, load Hammerspoon's IPC module in your
`init.lua` (`require("hs.ipc")`) and use the `hs` CLI, e.g.
`hs -c 'return spoon.WindowManager:status()'`. Note that this lets any process
running as your user execute Lua inside Hammerspoon.

## 📋 Requirements

- [Hammerspoon](http://www.hammerspoon.org/) 1.1 or later (developed and tested on 1.1.1)
- macOS 15 Sequoia (what the spoons are developed and tested on; older versions may work)
- Accessibility permission for Hammerspoon (System Settings → Privacy & Security → Accessibility)
- Meetings and DeskLights build a small helper on their first start, which needs the
  Xcode Command Line Tools (`xcode-select --install`). Meetings' helper asks for
  calendar access; DeskLights uses Hammerspoon's Input Monitoring permission

## 🐛 Troubleshooting

### Hotkeys not working
1. Check Accessibility permissions for Hammerspoon
2. Ensure no other apps are using the same hotkeys
3. Reload Hammerspoon config (`Cmd+R` in console)

### Badges/Windows not appearing
1. Check that windows are on the current space
2. Minimized and hidden windows, and non-standard windows (panels, HUDs), are intentionally skipped
3. Try increasing `maxWindows` if you have many windows

### Space switching issues
1. Mission Control must be enabled
2. Full-screen apps may interfere with space switching
3. Check Console.app for error messages

### Meetings shows ⚠︎ in the menu bar
Open its menu: the first row says what's wrong. **Allow Calendar Access…** opens the
Privacy setting; a failed helper build names the command to run. A Google calendar
shared with you that never shows up has to be ticked at
[calendar.google.com/calendar/syncselect](https://calendar.google.com/calendar/syncselect)
first.

### The DeskLights mat doesn't change
1. Quit Razer Synapse and OpenRGB: the spoon leaves the mat alone while they run
2. Allow Input Monitoring for Hammerspoon if the spoon asks, then reload Hammerspoon

## 🧪 Development

```bash
brew install lua@5.4 luacheck   # Hammerspoon embeds Lua 5.4
scripts/test.sh                 # luacheck + unit tests (same as CI)
scripts/test.sh windowcycle     # only spec files matching a filter
```

- **Tests** live in `tests/*_spec.lua` and run outside Hammerspoon against a fake
  `hs` (`tests/mock_hs.lua`) that models screens, Spaces, native tabs, timers,
  hotkeys and event taps. It counts Accessibility calls, so the specs also guard
  the per-keypress AX budget of WindowCycle and WindowQuickJump.
- **Shared code**: WindowCycle and WindowQuickJump share their window enumeration
  in `shared/windows.lua`. Each spoon ships a copy as `windows.lua` (spoons must be
  self-contained zips). After editing it, run `scripts/sync-shared.sh`; the tests
  fail if a copy drifts.
- **CI** (`.github/workflows/test.yml`) runs on every push and pull request, and
  the release workflow won't publish unless it passes.

## 🤝 Contributing

Pull requests are welcome. Run `scripts/test.sh` and add a spec for your change
(see Development above).

## 📄 License

This project is licensed under the MIT License - see the [LICENSE](LICENSE) file for details.

## 🙏 Acknowledgments

- [Hammerspoon](http://www.hammerspoon.org/) community for the excellent automation framework

## 👤 Author

**Andrew Dryga**

- GitHub: [@AndrewDryga](https://github.com/AndrewDryga)

## ⭐ Show your support

Give a ⭐️ if this project helped you!

Made with ❤️ for the Hammerspoon community
