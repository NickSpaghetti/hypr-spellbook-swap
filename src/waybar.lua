-- Serialize Waybar custom-module state to JSON at the I/O edge. Core hands us
-- a plain table (core.waybar_state); we turn it into the JSON object Waybar's
-- custom module expects. Kept out of core.lua so the pure logic stays free of
-- wire-format concerns.
--
-- This is a minimal encoder for the flat string/number/boolean tables we emit
-- -- NOT a general JSON library. Values come from the user's layouts.lua
-- (labels can contain quotes), so strings are escaped.
local Waybar = {}

local SHORT_ESCAPES = {
    [string.byte('"')] = '\\"',
    [string.byte("\\")] = "\\\\",
    [string.byte("\b")] = "\\b",
    [string.byte("\f")] = "\\f",
    [string.byte("\n")] = "\\n",
    [string.byte("\r")] = "\\r",
    [string.byte("\t")] = "\\t",
}

-- Quote + escape a Lua string as a JSON string, scanning bytes with a lookup
-- table (no pattern matching). Strings without escapable bytes take the zero
-- intermediate allocation path.
local function escape_string(str)
    local out = nil
    local run_start = 1
    for offset = 1, #str do
        local byte = string.byte(str, offset)
        local replacement = SHORT_ESCAPES[byte]
        if not replacement and byte < 32 then
            replacement = string.format("\\u%04x", byte)
        end
        if replacement then
            if not out then
                out = {}
            end
            if offset > run_start then
                out[#out + 1] = str:sub(run_start, offset - 1)
            end
            out[#out + 1] = replacement
            run_start = offset + 1
        end
    end
    if not out then
        return '"' .. str .. '"'
    end
    if run_start <= #str then
        out[#out + 1] = str:sub(run_start)
    end
    return '"' .. table.concat(out) .. '"'
end

-- Encode a flat table of string/number/boolean values as a JSON object. Keys
-- are sorted so the output is deterministic (and testable).
function Waybar.encode(object)
    local keys = {}
    for key in pairs(object) do
        keys[#keys + 1] = key
    end
    table.sort(keys)

    local parts = {}
    for _, key in ipairs(keys) do
        local value = object[key]
        local encoded
        if type(value) == "string" then
            encoded = escape_string(value)
        else
            encoded = tostring(value) -- number or boolean
        end
        parts[#parts + 1] = escape_string(key) .. ":" .. encoded
    end
    return "{" .. table.concat(parts, ",") .. "}"
end

return Waybar
