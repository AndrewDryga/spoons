-- Minimal JSON encode/decode for the tests (stands in for hs.json).

local M = {}

local function encodeString(s)
    return '"' .. s:gsub('[%c"\\]', function(c)
        local map = { ['"'] = '\\"', ["\\"] = "\\\\", ["\n"] = "\\n", ["\r"] = "\\r", ["\t"] = "\\t" }
        return map[c] or string.format("\\u%04x", c:byte())
    end) .. '"'
end

function M.encode(value)
    local t = type(value)
    if t == "nil" then return "null" end
    if t == "boolean" then return tostring(value) end
    if t == "number" then
        if value == math.floor(value) and math.abs(value) < 2 ^ 53 then return string.format("%d", value) end
        return string.format("%.17g", value)
    end
    if t == "string" then return encodeString(value) end
    if t == "table" then
        if #value > 0 or next(value) == nil then
            local parts = {}
            for i, v in ipairs(value) do parts[i] = M.encode(v) end
            return "[" .. table.concat(parts, ",") .. "]"
        end
        local keys = {}
        for k in pairs(value) do keys[#keys + 1] = k end
        table.sort(keys)
        local parts = {}
        for _, k in ipairs(keys) do parts[#parts + 1] = encodeString(tostring(k)) .. ":" .. M.encode(value[k]) end
        return "{" .. table.concat(parts, ",") .. "}"
    end
    error("cannot encode " .. t)
end

function M.decode(text)
    local pos = 1
    local function ws() pos = text:find("[^ \t\r\n]", pos) or #text + 1 end
    local value
    local function str()
        local out, i = {}, pos + 1
        while true do
            local c = text:sub(i, i)
            if c == "" then error("unterminated string") end
            if c == '"' then pos = i + 1; return table.concat(out) end
            if c == "\\" then
                local e = text:sub(i + 1, i + 1)
                if e == "u" then
                    out[#out + 1] = utf8.char(tonumber(text:sub(i + 2, i + 5), 16)); i = i + 6
                else
                    out[#out + 1] = ({ n = "\n", r = "\r", t = "\t", b = "\b", f = "\f" })[e] or e; i = i + 2
                end
            else
                out[#out + 1] = c; i = i + 1
            end
        end
    end
    value = function()
        ws()
        local c = text:sub(pos, pos)
        if c == "{" then
            pos = pos + 1
            local obj = {}
            ws()
            if text:sub(pos, pos) == "}" then pos = pos + 1; return obj end
            while true do
                ws()
                local k = str()
                ws(); assert(text:sub(pos, pos) == ":", "expected :"); pos = pos + 1
                obj[k] = value()
                ws()
                local d = text:sub(pos, pos); pos = pos + 1
                if d == "}" then return obj end
                assert(d == ",", "expected , in object")
            end
        elseif c == "[" then
            pos = pos + 1
            local arr = {}
            ws()
            if text:sub(pos, pos) == "]" then pos = pos + 1; return arr end
            while true do
                arr[#arr + 1] = value()
                ws()
                local d = text:sub(pos, pos); pos = pos + 1
                if d == "]" then return arr end
                assert(d == ",", "expected , in array")
            end
        elseif c == '"' then
            return str()
        elseif text:sub(pos, pos + 3) == "true" then pos = pos + 4; return true
        elseif text:sub(pos, pos + 4) == "false" then pos = pos + 5; return false
        elseif text:sub(pos, pos + 3) == "null" then pos = pos + 4; return nil
        else
            local n = text:match("^-?%d+%.?%d*[eE]?[-+]?%d*", pos)
            assert(n and n ~= "", "unexpected character at " .. pos)
            pos = pos + #n
            return tonumber(n)
        end
    end
    local result = value()
    ws()
    assert(pos > #text, "trailing data")
    return result
end

return M
