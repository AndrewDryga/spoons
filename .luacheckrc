-- luacheck config: Hammerspoon embeds Lua 5.4.
std = "lua54"
max_line_length = false
exclude_files = { "build/**" }

-- `hs` and `spoon` are Hammerspoon globals; spoons assign `hs = hs or {}`.
globals = { "hs", "spoon" }

-- Spoon methods keep `self` for the API even when they don't use it.
self = false

files["tests/**"] = {
    -- tests/run.lua defines the test DSL as globals for the spec files.
    globals = { "ROOT", "describe", "it", "eq", "truthy", "falsy", "contains", "loadSpoon", "print" },
}
