-- Hyprland glue for the layout-cycling feature. This is the thin I/O layer:
-- it wires the pure logic in core.lua to Hyprland's `hl` API (binds, events,
-- workspace rules, notifications) and to on-disk state. All decisions live in
-- core.
--
-- `Swap` is the module table exported by this file. Prefer loading it by name
-- after `make install`: `local sb = require("hypr-spellbook-swap")`.
local Swap = {}

local function dir_of(path)
    for offset = #path, 1, -1 do
        if path:sub(offset, offset) == "/" then
            return path:sub(1, offset - 1)
        end
    end
    return "."
end

local function script_dir()
    local source = debug.getinfo(1, "S").source
    if source:sub(1, 1) == "@" then
        source = source:sub(2)
    end
    return dir_of(source)
end

-- Shallow copy of `base` with `extra`'s keys layered on top. Returns `base`
-- unchanged when `extra` is nil.
local function merged(base, extra)
    if not extra then
        return base
    end
    local out = {}
    for key, value in pairs(base or {}) do
        out[key] = value
    end
    for key, value in pairs(extra) do
        out[key] = value
    end
    return out
end

local REPO = script_dir()
local core = dofile(REPO .. "/core.lua")

-- Filenames `make install` copies under ~/.local/share/hypr-spellbook-swap/icons.
-- Keys are icon_key values (lua:grid, not the runtime bare name).
local notify_icon_file = {
    scrolling = "scrolling.svg",
    dwindle = "dwindle.svg",
    master = "master.svg",
    monocle = "monocle.svg",
    ["lua:grid"] = "lua-grid.svg",
}

local ENOENT = 2

local function quoted_path(path)
    return "'" .. path .. "'"
end

local function exec_ok(result)
    return result == true or result == 0
end

local function ensure_dir(path)
    if not core.path_is_safe(path) then
        return false
    end
    local q = quoted_path(path)
    return exec_ok(os.execute("mkdir -p -- " .. q .. " && chmod 0700 -- " .. q))
end

local function chmod_file(path, mode)
    if not core.path_is_safe(path) then
        return false
    end
    return exec_ok(os.execute("chmod " .. mode .. " -- " .. quoted_path(path)))
end

local function write_atomic(path, temp_path, content, warn)
    os.remove(temp_path)
    local file, open_err = io.open(temp_path, "w")
    if not file then
        warn("could not open '" .. temp_path .. "' for writing: " .. tostring(open_err))
        return false
    end
    local wrote, write_err = file:write(content)
    local closed, close_err = file:close()
    if not wrote then
        os.remove(temp_path)
        warn("could not write '" .. temp_path .. "': " .. tostring(write_err))
        return false
    end
    if not closed then
        os.remove(temp_path)
        warn("could not close '" .. temp_path .. "': " .. tostring(close_err))
        return false
    end
    chmod_file(temp_path, "0600")
    local renamed, rename_err = os.rename(temp_path, path)
    if not renamed then
        os.remove(temp_path)
        warn("could not rename '" .. temp_path .. "' to '" .. path .. "': " .. tostring(rename_err))
        return false
    end
    return true
end

function Swap.setup(opts)
    opts = opts or {}

    -- Hyprland injects `hl` as a global into the config runtime, and required
    -- modules share it. Default to that global; opts.hl overrides it (used by
    -- the tests, and available for advanced setups).
    local hl = opts.hl or hl
    assert(
        hl,
        "hypr-spellbook-swap needs the Hyprland hl API: load it from a Hyprland Lua config, or pass opts.hl"
    )

    -- Warnings go to stderr (Hyprland's log) by default; opts.warn overrides it
    -- (used by the tests).
    local warn = opts.warn
        or function(message)
            io.stderr:write("[hypr-spellbook-swap] " .. message .. "\n")
        end

    local base = opts.layouts
    if base == nil then
        local layouts_path = opts.layouts_path or (REPO .. "/layouts.lua")
        local chunk, load_err = loadfile(layouts_path)
        if not chunk then
            error(
                "hypr-spellbook-swap: could not load layouts file '"
                    .. layouts_path
                    .. "': "
                    .. tostring(load_err)
            )
        end
        base = chunk()
    end
    if type(base) ~= "table" then
        error("hypr-spellbook-swap: layouts config must be a table, got " .. type(base))
    end

    -- Per-field overrides so layout config lives in hyprland.lua via setup opts.
    -- Copy first (merged with {}) so we never mutate the caller's table or the
    -- shared default. This matters because `make install` overwrites the
    -- installed layouts.lua, so editing it is not a durable place for user
    -- config. cycle/default replace; icons/labels merge onto the defaults.
    local config = merged(base, {})
    config.cycle = opts.cycle or config.cycle
    if type(config.cycle) ~= "table" then
        error("hypr-spellbook-swap: config.cycle must be a table, got " .. type(config.cycle))
    end
    config.default = opts.default or config.default
    config.icons = merged(config.icons, opts.icons)
    config.labels = merged(config.labels, opts.labels)

    local notify = core.resolve_flag(opts.notify, config.notify)
    local sticky = core.resolve_flag(opts.sticky, config.sticky)
    local engine = opts.notification_engine or config.notification_engine or "hyprland"
    local signal = opts.waybar_signal or config.waybar_signal or 8
    if not core.valid_waybar_signal(signal) then
        warn("waybar_signal '" .. tostring(signal) .. "' is not an integer in 0..30; using 8")
        signal = 8
    end
    local modifier = opts.mod or config.mod or "SUPER"
    local bind_key = opts.key or config.key or "L"

    local home = os.getenv("HOME")
    local state_dir = opts.state_dir
        or (home and home ~= "" and (home .. "/.local/state/hypr-spellbook-swap") or nil)
    local state_ok = false
    if not state_dir then
        warn("HOME is not set and opts.state_dir was not provided; persistence disabled")
    elseif not core.path_is_safe(state_dir) then
        warn("state_dir is unsafe (quote, NUL, or newline); persistence disabled")
    elseif not ensure_dir(state_dir) then
        warn("could not create state_dir '" .. state_dir .. "'; persistence disabled")
    else
        state_ok = true
    end
    local state_file = state_ok and (state_dir .. "/layouts") or nil
    local state_temp_file = state_ok and (state_file .. ".tmp") or nil
    local state = {} -- tagged key ("id:2" / "name:coding") -> layout name

    -- Register custom Lua layouts. Defaults to the bundled providers so the
    -- default cycle's "lua:grid" works out of the box. Pass register = {} to
    -- disable, or your own table to replace.
    local register = opts.register or config.register or dofile(REPO .. "/custom_layouts.lua")
    for name, provider in pairs(register) do
        hl.layout.register(name, provider)
    end

    -- Validate up front (Hyprland silently applies an unknown layout as dwindle,
    -- so catch typos here). Drop unknown entries from the cycle with a warning;
    -- opts.extra_layouts declares extra valid names (e.g. plugin layouts).
    local valid_lua = core.valid_lua_layouts(register, opts.extra_layouts)
    local kept, dropped = core.filter_cycle(config.cycle, valid_lua)
    for _, name in ipairs(dropped) do
        warn("custom layout '" .. name .. "' is not registered; removed from the cycle")
    end
    if core.is_lua_layout(config.default) and not valid_lua[config.default] then
        warn(
            "custom default layout '"
                .. tostring(config.default)
                .. "' is not registered; using 'dwindle'"
        )
        config.default = "dwindle"
    end
    if #kept == 0 then
        warn("no layouts left in the cycle; using the default '" .. config.default .. "'")
        kept = { config.default }
    end
    config.cycle = kept

    -- Persist the effective icons/labels so the out-of-process Waybar emit
    -- (which cannot see these setup opts) renders what you configured, not just
    -- the shipped defaults.
    if state_ok then
        local waybar_text, waybar_err = core.serialize_waybar_config(config)
        if not waybar_text then
            warn("could not serialize waybar config: " .. waybar_err)
        else
            local waybar_path = state_dir .. "/waybar"
            write_atomic(waybar_path, waybar_path .. ".tmp", waybar_text, warn)
        end
    end

    -- Apply using a string we formatted from a live object or a parsed id, never
    -- a raw file field. Numeric IDs only; special workspaces use the object's
    -- config_name because negative IDs are relative selectors in Hyprland.
    local function apply_to_object(workspace, layout)
        if core.is_positive_workspace_id(workspace.id) then
            hl.workspace_rule({ workspace = tostring(workspace.id), layout = layout })
            return
        end
        if workspace.special then
            local selector = workspace.config_name or workspace.name
            if selector then
                hl.workspace_rule({ workspace = selector, layout = layout })
            end
        end
    end

    local function apply_id(id, layout)
        hl.workspace_rule({ workspace = tostring(id), layout = layout })
    end

    local function active_workspace()
        if hl.get_active_special_workspace then
            local special = hl.get_active_special_workspace()
            if special then
                return special
            end
        end
        return hl.get_active_workspace()
    end

    local function live_workspaces()
        if hl.get_workspaces then
            return hl.get_workspaces() or {}
        end
        return {}
    end

    local function find_workspace_by_key(want)
        for _, workspace in ipairs(live_workspaces()) do
            if core.persist_key(workspace) == want then
                return workspace
            end
        end
        local active = active_workspace()
        if active and core.persist_key(active) == want then
            return active
        end
        return nil
    end

    local function name_match_count(name)
        local count = 0
        for _, workspace in ipairs(live_workspaces()) do
            if workspace.name == name then
                count = count + 1
            end
        end
        return count
    end

    local function unique_named(name)
        local found = nil
        local count = 0
        for _, workspace in ipairs(live_workspaces()) do
            if workspace.name == name then
                count = count + 1
                found = workspace
            end
        end
        if count > 1 then
            warn("workspace name '" .. name .. "' matches more than one workspace; skipped")
            return nil
        end
        return found
    end

    local function persist()
        if not state_ok then
            return
        end
        write_atomic(state_file, state_temp_file, core.serialize_state(state), warn)
    end

    local function save_layout(workspace, layout)
        core.put_saved(state, workspace, layout)
        persist()
    end

    local function read_state(path)
        local file, open_err, errno = io.open(path, "r")
        if not file then
            if errno == ENOENT then
                return nil, nil, true
            end
            return nil, path .. ": " .. tostring(open_err), false
        end
        local content, read_err = file:read("*a")
        file:close()
        if content == nil then
            return nil, path .. ": " .. tostring(read_err), false
        end
        local parsed, parse_err = core.parse_state(content)
        if parse_err then
            return nil, core.format_parse_error(path, parse_err), false
        end
        return parsed, nil, false
    end

    local function signal_waybar()
        hl.exec_cmd("pkill -RTMIN+" .. signal .. " waybar")
    end

    local function restore_workspace(workspace)
        if not workspace then
            return false
        end
        local saved = core.saved_layout(state, workspace)
        if not saved then
            return false
        end
        local name = workspace.name
        if type(name) == "string" and state[core.name_key(name)] == saved then
            if hl.get_workspaces and name_match_count(name) > 1 then
                warn("workspace name '" .. name .. "' matches more than one workspace; skipped")
                return false
            end
        end
        if not core.match_key({ saved }, workspace.tiled_layout) then
            apply_to_object(workspace, saved)
            return true
        end
        return false
    end

    local function restore_active(workspace)
        restore_workspace(workspace or hl.get_active_workspace())
        signal_waybar()
    end

    local function announce(layout)
        local _, label = core.icon_and_label(config, layout)
        if engine == "sway" then
            local file = notify_icon_file[core.icon_key(config, layout)]
            local image
            if file and home and home ~= "" then
                local path = home .. "/.local/share/hypr-spellbook-swap/icons/" .. file
                if core.path_is_safe(path) then
                    image = quoted_path(path)
                end
            end
            hl.exec_cmd(core.notify_send_cmd(label, image))
        else
            hl.notification.create({ text = label, icon = "ok", timeout = 1500 })
        end
    end

    -- Runtime backstop: layout changes apply asynchronously, so after a short
    -- delay read back the actual layout. If it differs from what we asked for,
    -- Hyprland fell back (the name was not really available) -- warn.
    local function verify_applied(target, requested)
        if not hl.timer then
            save_layout(target, requested)
            return
        end
        local want = core.persist_key(target)
        local timer
        timer = hl.timer(function()
            if timer and timer.set_enabled then
                timer:set_enabled(false)
            end
            local workspace = find_workspace_by_key(want)
            if workspace then
                if core.match_key({ requested }, workspace.tiled_layout) then
                    save_layout(workspace, requested)
                else
                    warn(
                        "layout '"
                            .. requested
                            .. "' did not apply (now '"
                            .. tostring(workspace.tiled_layout)
                            .. "'); is it available?"
                    )
                end
            end
        end, { timeout = 100, type = "repeat" })
    end

    local function cycle()
        local workspace = active_workspace()
        if not workspace then
            warn("no active workspace; cycle skipped")
            return
        end
        local next_layout = core.next_layout(config, workspace.tiled_layout)
        apply_to_object(workspace, next_layout)
        if notify then
            announce(next_layout)
        end
        signal_waybar()
        verify_applied(workspace, next_layout)
    end

    -- Same closure as the keybind. Waybar on-click reaches it with
    -- `hyprctl eval 'require("hypr-spellbook-swap").cycle()'`.
    Swap.cycle = cycle

    -- Runtime layout changes are dropped on reload, so re-apply saved layouts on
    -- setup when sticky is enabled. Named entries with no live object stay pending.
    if sticky then
        if state_ok then
            local loaded, load_err = read_state(state_file)
            if loaded then
                state = loaded
            else
                if load_err then
                    warn("ignoring invalid sticky state: " .. load_err)
                end
                local recovered, rec_err, rec_missing = read_state(state_temp_file)
                if recovered then
                    state = recovered
                    local renamed, rename_err = os.rename(state_temp_file, state_file)
                    if renamed then
                        chmod_file(state_file, "0600")
                    else
                        warn("could not promote recovered state file: " .. tostring(rename_err))
                    end
                elseif rec_err and not rec_missing then
                    warn("ignoring invalid temp sticky state: " .. rec_err)
                end
            end
        end
        local filtered, invalid_workspaces = core.filter_state(state, config.cycle)
        state = filtered
        for _, key in ipairs(invalid_workspaces) do
            warn("saved layout for workspace " .. key .. " is no longer configured; removed")
        end
        if #invalid_workspaces > 0 then
            persist()
        end
        for key, layout in pairs(state) do
            local kind, identity = core.state_kind(key)
            if kind == "id" then
                apply_id(tonumber(identity), layout)
            elseif kind == "name" then
                local workspace = unique_named(identity)
                if workspace then
                    apply_to_object(workspace, layout)
                end
            end
        end
    end

    hl.bind(modifier .. " + " .. bind_key, cycle)
    if sticky then
        -- Re-apply after Hyprland creates or activates a window, since the
        -- default layout can replace the startup rule during app launch.
        -- workspace.created applies pending named entries once the object exists.
        hl.on("workspace.created", restore_workspace)
        hl.on("workspace.active", restore_active)
        hl.on("window.open", function()
            if restore_workspace(hl.get_active_workspace()) then
                signal_waybar()
            end
        end)
    else
        hl.on("workspace.active", signal_waybar)
    end
    hl.on("monitor.focused", signal_waybar)
end

return Swap
