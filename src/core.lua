-- Pure layout-cycling logic: no `hl`, no io, no side effects. This is the
-- unit-tested surface; spellbook_swap.lua wires it to Hyprland.
--
-- `Core` is the module table: the set of functions this file exports. Callers
-- load it with `local core = dofile("core.lua")` and call `core.<fn>(...)`.
local Core = {}

-- Hyprland references a custom Lua layout as "lua:<name>" in config, but
-- reports the bare "<name>" at runtime.
-- https://wiki.hypr.land/Configuring/Layouts/Custom-Layouts/
local LUA_PREFIX = "lua:"

-- Strip the "lua:" reference prefix so a configured "lua:grid" matches the
-- runtime "grid".
local function bare_name(name)
    if name:sub(1, #LUA_PREFIX) == LUA_PREFIX then
        return name:sub(#LUA_PREFIX + 1)
    end
    return name
end

function Core.layout_matches(configured, tiled_layout)
    return configured == tiled_layout or bare_name(configured) == tiled_layout
end

function Core.match_key(cycle, tiled_layout)
    for position, name in ipairs(cycle) do
        if Core.layout_matches(name, tiled_layout) then
            return name, position
        end
    end
    return nil, nil
end

function Core.next_layout(config, tiled_layout)
    local current, index = Core.match_key(config.cycle, tiled_layout)
    if not current then
        return config.default
    end
    return config.cycle[(index % #config.cycle) + 1]
end

function Core.prev_layout(config, tiled_layout)
    local current, index = Core.match_key(config.cycle, tiled_layout)
    if not current then
        return config.default
    end
    local count = #config.cycle
    return config.cycle[((index - 2) % count) + 1]
end

function Core.resolve_flag(option_value, config_value)
    if option_value ~= nil then
        return option_value
    end
    if config_value ~= nil then
        return config_value
    end
    return false
end

function Core.icon_key(config, tiled_layout)
    if config.icons and config.icons[tiled_layout] then
        return tiled_layout
    end
    return LUA_PREFIX .. tiled_layout
end

-- Resolve the icon glyph and human label for a layout, with fallbacks ("?" icon,
-- the layout name as label). Shared by the notification and the Waybar edge.
function Core.icon_and_label(config, layout)
    local key = Core.icon_key(config, layout)
    local icon = (config.icons and config.icons[key]) or "?"
    local label = (config.labels and config.labels[key]) or layout
    return icon, label
end

-- Build the Waybar custom-module state as a plain Lua table. Core stays
-- decoupled from Waybar's wire format: the I/O edge (waybar_emit.lua) serializes
-- and escapes this to JSON.
function Core.waybar_state(config, tiled_layout)
    local icon, label = Core.icon_and_label(config, tiled_layout)
    return {
        text = icon,
        tooltip = "Layout: " .. label,
        class = bare_name(tiled_layout),
    }
end

-- Single-quote a string for POSIX /bin/sh without Lua patterns.
function Core.shell_quote(text)
    local parts = { "'" }
    for i = 1, #text do
        local ch = text:sub(i, i)
        if ch == "'" then
            parts[#parts + 1] = "'\\''"
        else
            parts[#parts + 1] = ch
        end
    end
    parts[#parts + 1] = "'"
    return table.concat(parts)
end

function Core.valid_waybar_signal(signal)
    return type(signal) == "number"
        and signal == math.floor(signal)
        and signal >= 0
        and signal <= 30
end

function Core.notify_send_cmd(label, image_path)
    -- Body is the label only. The PUA glyph belongs to Waybar; swaync does not
    -- load the layout font, so putting it in the text is a tofu box. -i fills
    -- the image slot. The path is quoted by the caller.
    local quoted_label = Core.shell_quote(tostring(label))
    if image_path then
        return string.format(
            "notify-send -t 1500 -a hypr-spellbook-swap -i %s 'Layout' %s",
            image_path,
            quoted_label
        )
    end
    return string.format("notify-send -t 1500 -a hypr-spellbook-swap 'Layout' %s", quoted_label)
end

-- Sticky state is tagged `id:<n>=<layout>` / `name:<name>=<layout>`.
-- `id:` is ours so Lua does not collapse t[2] and t["2"]. `name:` and
-- `special:` are Hyprland prefixes:
-- https://wiki.hypr.land/Configuring/Basics/Dispatchers/#workspace-selectors
-- https://wiki.hypr.land/Configuring/Basics/Dispatchers/#special-workspace
-- Lua has no encode or charset helpers, and we do not use patterns.
-- https://www.lua.org/manual/5.4/manual.html#pdf-string.format
-- https://www.lua.org/manual/5.4/manual.html#pdf-tonumber
local ID_PREFIX = "id:"
local NAME_PREFIX = "name:"
local SPECIAL_PREFIX = "special:"
local ICON_PREFIX = "icon:"
local LABEL_PREFIX = "label:"
local FORMAT_VERSION = "v1"
-- Inclusive numeric IDs. Same Dispatchers section as name: / previous.
local MIN_WORKSPACE_ID = 1
local MAX_WORKSPACE_ID = 2147483647
-- Bytes that would break our `key=value` lines.
local FORBIDDEN_VALUE_CHARS = "\n\r\0"
local FORBIDDEN_KEY_CHARS = "=\n\r\0"
local DIGITS = "0123456789"
-- Wiki example is `name:Better anime`. Punctuation stays out so a name
-- cannot be a rule selector (`w[tv1]`, `m[DP-1]`, `r[2-4]`):
-- https://wiki.hypr.land/Configuring/Basics/Workspace-Rules/#workspace-selectors
local LETTERS = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz"
local NAME_CHARS = LETTERS .. DIGITS .. "._- "

-- Dispatcher tokens, not workspace names. `next` is in Hyprland's parser:
-- https://wiki.hypr.land/Configuring/Basics/Dispatchers/#workspace-selectors
-- https://github.com/hyprwm/Hyprland/blob/main/src/helpers/MiscFunctions.cpp
local RESERVED_NAMES = {
    previous = true,
    previous_per_monitor = true,
    empty = true,
    next = true,
    special = true,
}

local function has_char(s, ch)
    return s:find(ch, 1, true) ~= nil
end

local function has_any_char(s, chars)
    for i = 1, #chars do
        if s:find(chars:sub(i, i), 1, true) ~= nil then
            return true
        end
    end
    return false
end

local function make_byte_set(chars)
    local set = {}
    for i = 1, #chars do
        set[string.byte(chars, i)] = true
    end
    return set
end

local DIGIT_BYTES = make_byte_set(DIGITS)
local LETTER_BYTES = make_byte_set(LETTERS)
local NAME_BYTES = make_byte_set(NAME_CHARS)
local SPACE_BYTE = string.byte(" ")

local function bytes_ok(s, allowed_bytes)
    for i = 1, #s do
        if not allowed_bytes[string.byte(s, i)] then
            return false
        end
    end
    return true
end

function Core.valid_workspace_name(name)
    if type(name) ~= "string" or name == "" then
        return false
    end
    if name:sub(1, #SPECIAL_PREFIX) == SPECIAL_PREFIX then
        name = name:sub(#SPECIAL_PREFIX + 1)
        if name == "" then
            return false
        end
    end
    if string.byte(name, 1) == SPACE_BYTE or string.byte(name, #name) == SPACE_BYTE then
        return false
    end
    if RESERVED_NAMES[name] then
        return false
    end
    return LETTER_BYTES[string.byte(name, 1)] == true and bytes_ok(name, NAME_BYTES)
end

local function parse_id(text)
    if text == "" or not bytes_ok(text, DIGIT_BYTES) then
        return nil
    end
    local n = tonumber(text, 10)
    if not n or n < MIN_WORKSPACE_ID or n > MAX_WORKSPACE_ID then
        return nil
    end
    return n
end

function Core.is_positive_workspace_id(id)
    return type(id) == "number"
        and id == math.floor(id)
        and id >= MIN_WORKSPACE_ID
        and id <= MAX_WORKSPACE_ID
end

function Core.state_kind(key)
    if type(key) ~= "string" then
        return nil
    end
    if key:sub(1, #ID_PREFIX) == ID_PREFIX then
        return "id", key:sub(#ID_PREFIX + 1)
    end
    if key:sub(1, #NAME_PREFIX) == NAME_PREFIX then
        return "name", key:sub(#NAME_PREFIX + 1)
    end
    return nil
end

function Core.id_key(id)
    return ID_PREFIX .. tostring(id)
end

function Core.name_key(name)
    return NAME_PREFIX .. name
end

function Core.persist_key(workspace)
    if not workspace then
        return nil
    end
    local id = workspace.id
    local name = workspace.name
    if workspace.special then
        if Core.valid_workspace_name(name) then
            return Core.name_key(name)
        end
        return nil
    end
    if type(name) == "string" and name ~= tostring(id) and Core.valid_workspace_name(name) then
        return Core.name_key(name)
    end
    if Core.is_positive_workspace_id(id) then
        return Core.id_key(id)
    end
    return nil
end

function Core.saved_layout(state, workspace)
    if not state or not workspace then
        return nil
    end
    local name = workspace.name
    if type(name) == "string" and name ~= "" then
        local by_name = state[Core.name_key(name)]
        if by_name then
            return by_name
        end
    end
    if workspace.id ~= nil then
        return state[Core.id_key(workspace.id)]
    end
    return nil
end

function Core.put_saved(state, workspace, layout)
    local key = Core.persist_key(workspace)
    if not key then
        return nil
    end
    local kind = Core.state_kind(key)
    if kind == "name" then
        if workspace.id ~= nil then
            state[Core.id_key(workspace.id)] = nil
        end
    elseif type(workspace.name) == "string" then
        state[Core.name_key(workspace.name)] = nil
    end
    state[key] = layout
    return key
end

function Core.clear_saved(state, workspace)
    if not state or not workspace then
        return false
    end
    local removed = false
    if workspace.id ~= nil then
        local id_k = Core.id_key(workspace.id)
        if state[id_k] ~= nil then
            state[id_k] = nil
            removed = true
        end
    end
    if type(workspace.name) == "string" and workspace.name ~= "" then
        local name_k = Core.name_key(workspace.name)
        if state[name_k] ~= nil then
            state[name_k] = nil
            removed = true
        end
    end
    return removed
end

-- Reject state_dir values that would break single-quoting into mkdir/chmod.
function Core.path_is_safe(path)
    if type(path) ~= "string" or path == "" then
        return false
    end
    return not has_char(path, "'") and not has_char(path, "\n") and not has_char(path, "\0")
end

function Core.format_parse_error(path, err)
    return string.format("%s:%d: %s", path, err.line, err.reason)
end

function Core.serialize_state(state)
    local lines = {}
    for key, layout in pairs(state) do
        local kind, identity = Core.state_kind(key)
        if
            kind
            and type(layout) == "string"
            and layout ~= ""
            and not has_any_char(identity, FORBIDDEN_KEY_CHARS)
            and not has_any_char(layout, FORBIDDEN_KEY_CHARS)
        then
            lines[#lines + 1] = kind .. ":" .. identity .. "=" .. layout
        end
    end
    table.sort(lines)
    if #lines == 0 then
        return FORMAT_VERSION .. "\n"
    end
    return FORMAT_VERSION .. "\n" .. table.concat(lines, "\n") .. "\n"
end

local function parse_state_line(line)
    local separator = line:find("=", 1, true)
    if not separator then
        return nil, nil, "missing '=' separator"
    end
    local left = line:sub(1, separator - 1)
    local layout = line:sub(separator + 1)
    if layout == "" then
        return nil, nil, "empty layout value"
    end
    if has_any_char(layout, FORBIDDEN_KEY_CHARS) then
        return nil, nil, "layout contains forbidden character"
    end
    if left:sub(1, #ID_PREFIX) == ID_PREFIX then
        local raw_id = left:sub(#ID_PREFIX + 1)
        local id = parse_id(raw_id)
        if not id then
            return nil, nil, "invalid workspace id '" .. raw_id .. "'"
        end
        return Core.id_key(id), layout, nil
    end
    if left:sub(1, #NAME_PREFIX) == NAME_PREFIX then
        local name = left:sub(#NAME_PREFIX + 1)
        if not Core.valid_workspace_name(name) then
            return nil, nil, "invalid workspace name '" .. name .. "'"
        end
        return Core.name_key(name), layout, nil
    end
    return nil, nil, "unknown key prefix (expected 'id:' or 'name:')"
end

-- Parse a v1 state file (`v1` header followed by tagged `id:` / `name:` lines).
-- Splits on the first "=" with plain find and validates against the allowlist.
-- Returns `state, nil` on success or `nil, { line, raw, reason }` on error.
function Core.parse_state(text)
    if type(text) ~= "string" or text == "" then
        return nil, { line = 1, raw = "", reason = "empty state file (expected 'v1' header)" }
    end
    local state = {}
    local pos = 1
    local line_num = 0
    while pos <= #text do
        line_num = line_num + 1
        local newline = text:find("\n", pos, true)
        local line_end = newline and newline - 1 or #text
        local line = text:sub(pos, line_end)
        pos = line_end + 2

        if has_char(line, "\r") then
            return nil,
                {
                    line = line_num,
                    raw = line,
                    reason = "unexpected CR (CRLF line endings are not supported)",
                }
        end

        if line_num == 1 then
            if line ~= FORMAT_VERSION then
                return nil,
                    {
                        line = 1,
                        raw = line,
                        reason = "expected '" .. FORMAT_VERSION .. "' header, got '" .. line .. "'",
                    }
            end
        elseif line ~= "" then
            local key, layout, reason = parse_state_line(line)
            if not key then
                return nil, { line = line_num, raw = line, reason = reason }
            end
            if state[key] ~= nil then
                return nil,
                    {
                        line = line_num,
                        raw = line,
                        reason = "duplicate key '" .. key .. "'",
                    }
            end
            state[key] = layout
        end
    end
    return state, nil
end

-- Keep saved layouts that still belong to the configured cycle. Removed or
-- renamed layouts are discarded so Hyprland can use its configured default.
function Core.filter_state(state, cycle)
    local filtered = {}
    local dropped = {}
    for key, layout in pairs(state) do
        if Core.match_key(cycle, layout) then
            filtered[key] = layout
        else
            dropped[#dropped + 1] = key
        end
    end
    return filtered, dropped
end

-- Does a layout name refer to a custom Lua layout ("lua:<name>")?
function Core.is_lua_layout(name)
    return name:sub(1, #LUA_PREFIX) == LUA_PREFIX
end

-- The set of valid custom (lua:) layout names: the register keys plus any extras
-- the user declares (lua: layouts registered outside this module). Built-in and
-- plugin names are NOT tracked -- Hyprland owns that namespace and gives no way
-- to enumerate it, so bare names pass through and the runtime read-back catches
-- one that does not actually apply.
function Core.valid_lua_layouts(register, extra)
    local set = {}
    for name in pairs(register or {}) do
        set[LUA_PREFIX .. name] = true
    end
    for _, name in ipairs(extra or {}) do
        set[name] = true
    end
    return set
end

-- Keep every bare name; drop only lua: entries that are not registered.
function Core.filter_cycle(cycle, valid_lua)
    local kept, dropped = {}, {}
    for _, name in ipairs(cycle) do
        if Core.is_lua_layout(name) and not valid_lua[name] then
            dropped[#dropped + 1] = name
        else
            kept[#kept + 1] = name
        end
    end
    return kept, dropped
end

local function append_waybar_entries(lines, prefix, map)
    local keys = {}
    for name in pairs(map or {}) do
        keys[#keys + 1] = name
    end
    table.sort(keys)
    for _, name in ipairs(keys) do
        local value = map[name]
        if type(name) ~= "string" or name == "" or has_any_char(name, FORBIDDEN_KEY_CHARS) then
            return "invalid " .. prefix .. " key '" .. tostring(name) .. "'"
        end
        if type(value) ~= "string" or has_any_char(value, FORBIDDEN_VALUE_CHARS) then
            return "invalid " .. prefix .. " value for '" .. name .. "'"
        end
        lines[#lines + 1] = prefix .. name .. "=" .. value
    end
    return nil
end

-- Serialize the effective icons/labels as a v1 key-value data file (never
-- executed as Lua). sb.setup writes this so the out-of-process Waybar emit
-- reads the SAME config you configured, not just the shipped defaults.
function Core.serialize_waybar_config(config)
    local lines = {}
    local err = append_waybar_entries(lines, ICON_PREFIX, config.icons)
    if err then
        return nil, err
    end
    err = append_waybar_entries(lines, LABEL_PREFIX, config.labels)
    if err then
        return nil, err
    end
    if #lines == 0 then
        return FORMAT_VERSION .. "\n", nil
    end
    return FORMAT_VERSION .. "\n" .. table.concat(lines, "\n") .. "\n", nil
end

local function parse_waybar_line(line)
    local separator = line:find("=", 1, true)
    if not separator then
        return nil, nil, nil, "missing '=' separator"
    end
    local left = line:sub(1, separator - 1)
    local value = line:sub(separator + 1)
    if has_any_char(value, FORBIDDEN_VALUE_CHARS) then
        return nil, nil, nil, "value contains forbidden character"
    end
    local section, key
    if left:sub(1, #ICON_PREFIX) == ICON_PREFIX then
        section = "icons"
        key = left:sub(#ICON_PREFIX + 1)
    elseif left:sub(1, #LABEL_PREFIX) == LABEL_PREFIX then
        section = "labels"
        key = left:sub(#LABEL_PREFIX + 1)
    else
        return nil, nil, nil, "unknown key prefix (expected 'icon:' or 'label:')"
    end
    if key == "" or has_any_char(key, FORBIDDEN_KEY_CHARS) then
        return nil, nil, nil, "invalid key '" .. key .. "'"
    end
    return section, key, value, nil
end

-- Parse a v1 Waybar config file (`v1` header followed by `icon:<k>=<v>` and
-- `label:<k>=<v>` lines). Returns `{ icons = ..., labels = ... }, nil` on
-- success or `nil, { line, raw, reason }` on error.
function Core.parse_waybar_config(text)
    if type(text) ~= "string" or text == "" then
        return nil, { line = 1, raw = "", reason = "empty waybar config (expected 'v1' header)" }
    end
    local result = { icons = {}, labels = {} }
    local pos = 1
    local line_num = 0
    while pos <= #text do
        line_num = line_num + 1
        local newline = text:find("\n", pos, true)
        local line_end = newline and newline - 1 or #text
        local line = text:sub(pos, line_end)
        pos = line_end + 2

        if has_char(line, "\r") then
            return nil,
                {
                    line = line_num,
                    raw = line,
                    reason = "unexpected CR (CRLF line endings are not supported)",
                }
        end

        if line_num == 1 then
            if line ~= FORMAT_VERSION then
                return nil,
                    {
                        line = 1,
                        raw = line,
                        reason = "expected '" .. FORMAT_VERSION .. "' header, got '" .. line .. "'",
                    }
            end
        elseif line ~= "" then
            local section, key, value, reason = parse_waybar_line(line)
            if not section then
                return nil, { line = line_num, raw = line, reason = reason }
            end
            if result[section][key] ~= nil then
                local prefix = section == "icons" and ICON_PREFIX or LABEL_PREFIX
                return nil,
                    {
                        line = line_num,
                        raw = line,
                        reason = "duplicate key '" .. prefix .. key .. "'",
                    }
            end
            result[section][key] = value
        end
    end
    return result, nil
end

return Core
