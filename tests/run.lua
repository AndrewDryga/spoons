-- Test runner for the spoons. No dependencies beyond Lua 5.4 (Hammerspoon's Lua).
--
--   lua5.4 tests/run.lua                 -- run every tests/*_spec.lua
--   lua5.4 tests/run.lua windows_spec    -- run matching spec files only
--
-- Specs call the globals below: describe(name, fn), it(name, fn), and the
-- assertions eq / truthy / falsy / contains. Run from the repository root.

package.path = "./tests/?.lua;" .. package.path

ROOT = "."
local results = { passed = 0, failed = 0, failures = {} }
local prefix = {}

function describe(name, fn)
    prefix[#prefix + 1] = name
    fn()
    prefix[#prefix] = nil
end

function it(name, fn)
    local full = table.concat(prefix, " > ") .. " > " .. name
    local ok, err = xpcall(fn, debug.traceback)
    if ok then
        results.passed = results.passed + 1
    else
        results.failed = results.failed + 1
        results.failures[#results.failures + 1] = { name = full, err = err }
    end
end

local function show(v)
    if type(v) == "string" then return string.format("%q", v) end
    return tostring(v)
end

function eq(actual, expected, msg)
    if actual ~= expected then
        error(string.format("%sexpected %s, got %s", msg and (msg .. ": ") or "", show(expected), show(actual)), 2)
    end
end

function truthy(v, msg)
    if not v then error(msg or ("expected truthy, got " .. show(v)), 2) end
end

function falsy(v, msg)
    if v then error(msg or ("expected falsy, got " .. show(v)), 2) end
end

function contains(haystack, needle, msg)
    if type(haystack) == "table" then
        for _, v in ipairs(haystack) do if v == needle then return end end
        error(string.format("%sexpected list to contain %s", msg and (msg .. ": ") or "", show(needle)), 2)
    end
    if not tostring(haystack):find(needle, 1, true) then
        error(string.format("%sexpected %s to contain %s", msg and (msg .. ": ") or "", show(haystack), show(needle)), 2)
    end
end

--- Load a spoon fresh (spoons keep module-level state, so each test gets its own copy).
function loadSpoon(name)
    return dofile(ROOT .. "/Spoons/" .. name .. ".spoon/init.lua")
end

local filter = arg[1]
local listing = io.popen("ls tests/*_spec.lua 2>/dev/null")
local specs = {}
for path in listing:lines() do
    if not filter or path:find(filter, 1, true) then specs[#specs + 1] = path end
end
listing:close()
if #specs == 0 then
    io.stderr:write("no spec files found (run from the repository root)\n")
    os.exit(1)
end

for _, path in ipairs(specs) do
    local ok, err = xpcall(dofile, debug.traceback, path)
    if not ok then
        results.failed = results.failed + 1
        results.failures[#results.failures + 1] = { name = path .. " (load)", err = err }
    end
end

for _, f in ipairs(results.failures) do
    io.write("\nFAIL ", f.name, "\n", f.err, "\n")
end
io.write(string.format("\n%d passed, %d failed (%s)\n", results.passed, results.failed, _VERSION))
os.exit(results.failed == 0 and 0 or 1)
