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

-- Apply using a string we formatted from a live object or a parsed id, never
-- a raw file field. Numeric IDs only; special workspaces use the object's
-- config_name because negative IDs are relative selectors in Hyprland.
local function apply_to_object(ctx, workspace, layout)
    if core.is_positive_workspace_id(workspace.id) then
        ctx.hl.workspace_rule({ workspace = tostring(workspace.id), layout = layout })
        return
    end
    if workspace.special then
        local selector = workspace.config_name or workspace.name
        if selector then
            ctx.hl.workspace_rule({ workspace = selector, layout = layout })
        end
    end
end

local function apply_id(ctx, id, layout)
    ctx.hl.workspace_rule({ workspace = tostring(id), layout = layout })
end

local function active_workspace(ctx)
    if ctx.hl.get_active_special_workspace then
        local special = ctx.hl.get_active_special_workspace()
        if special then
            return special
        end
    end
    return ctx.hl.get_active_workspace()
end

local function live_workspaces(ctx)
    if ctx.hl.get_workspaces then
        return ctx.hl.get_workspaces() or {}
    end
    return {}
end

local function find_workspace_by_key(ctx, want)
    for _, workspace in ipairs(live_workspaces(ctx)) do
        if core.persist_key(workspace) == want then
            return workspace
        end
    end
    local active = active_workspace(ctx)
    if active and core.persist_key(active) == want then
        return active
    end
    return nil
end

local function find_named_workspace(ctx, name)
    local found = nil
    local count = 0
    for _, workspace in ipairs(live_workspaces(ctx)) do
        if workspace.name == name then
            count = count + 1
            found = workspace
        end
    end
    return found, count
end

local function persist(ctx)
    if not ctx.state_ok then
        return
    end
    write_atomic(ctx.state_file, ctx.state_temp_file, core.serialize_state(ctx.state), ctx.warn)
end

local function save_layout(ctx, workspace, layout)
    core.put_saved(ctx.state, workspace, layout)
    persist(ctx)
end

local function signal_waybar(ctx)
    ctx.hl.exec_cmd("pkill -RTMIN+" .. ctx.signal .. " waybar")
end

local function restore_workspace(ctx, workspace)
    if not workspace then
        return false
    end
    local saved = core.saved_layout(ctx.state, workspace)
    if not saved then
        return false
    end
    local name = workspace.name
    if type(name) == "string" and ctx.state[core.name_key(name)] == saved then
        local _, count = find_named_workspace(ctx, name)
        if ctx.hl.get_workspaces and count > 1 then
            ctx.warn("workspace name '" .. name .. "' matches more than one workspace; skipped")
            return false
        end
    end
    if not core.layout_matches(saved, workspace.tiled_layout) then
        apply_to_object(ctx, workspace, saved)
        return true
    end
    return false
end

local function announce(ctx, layout)
    local _, label = core.icon_and_label(ctx.config, layout)
    if ctx.engine == "sway" then
        local file = notify_icon_file[core.icon_key(ctx.config, layout)]
        local image
        if file and ctx.home and ctx.home ~= "" then
            local path = ctx.home .. "/.local/share/hypr-spellbook-swap/icons/" .. file
            if core.path_is_safe(path) then
                image = quoted_path(path)
            end
        end
        ctx.hl.exec_cmd(core.notify_send_cmd(label, image))
    else
        ctx.hl.notification.create({ text = label, icon = "ok", timeout = 1500 })
    end
end

-- Runtime backstop: layout changes apply asynchronously, so after a short
-- delay read back the actual layout. If it differs from what we asked for,
-- Hyprland fell back (the name was not really available) -- warn.
local function verify_applied(ctx, target, requested)
    if not ctx.hl.timer then
        save_layout(ctx, target, requested)
        return
    end
    local want = core.persist_key(target)
    local timer
    timer = ctx.hl.timer(function()
        if timer and timer.set_enabled then
            timer:set_enabled(false)
        end
        local workspace = find_workspace_by_key(ctx, want)
        if workspace then
            if core.layout_matches(requested, workspace.tiled_layout) then
                save_layout(ctx, workspace, requested)
            else
                ctx.warn(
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

local function switch_active(ctx, workspace, layout)
    apply_to_object(ctx, workspace, layout)
    if ctx.notify then
        announce(ctx, layout)
    end
    signal_waybar(ctx)
    verify_applied(ctx, workspace, layout)
end

local function cycle_active(ctx, step_fn)
    local workspace = active_workspace(ctx)
    if not workspace then
        ctx.warn("no active workspace; cycle skipped")
        return
    end
    switch_active(ctx, workspace, step_fn(ctx.config, workspace.tiled_layout))
end

local function set_active(ctx, layout)
    if type(layout) ~= "string" or layout == "" then
        ctx.warn("set requires a non-empty layout name")
        return false
    end
    local resolved = core.match_key(ctx.config.cycle, layout) or layout
    if core.is_lua_layout(resolved) and not ctx.valid_lua[resolved] then
        ctx.warn("custom layout '" .. resolved .. "' is not registered; set skipped")
        return false
    end
    local workspace = active_workspace(ctx)
    if not workspace then
        ctx.warn("no active workspace; set skipped")
        return false
    end
    switch_active(ctx, workspace, resolved)
    return true
end

local function reset_active(ctx)
    local workspace = active_workspace(ctx)
    if not workspace then
        ctx.warn("no active workspace; reset skipped")
        return false
    end
    if core.clear_saved(ctx.state, workspace) then
        persist(ctx)
    end
    local default_layout = ctx.config.default
    apply_to_object(ctx, workspace, default_layout)
    if ctx.notify then
        announce(ctx, default_layout)
    end
    signal_waybar(ctx)
    return true
end

local function restore_sticky_state(ctx)
    if ctx.state_ok then
        local loaded, load_err = read_state(ctx.state_file)
        if loaded then
            ctx.state = loaded
        else
            if load_err then
                ctx.warn("ignoring invalid sticky state: " .. load_err)
            end
            local recovered, rec_err, rec_missing = read_state(ctx.state_temp_file)
            if recovered then
                ctx.state = recovered
                local renamed, rename_err = os.rename(ctx.state_temp_file, ctx.state_file)
                if renamed then
                    chmod_file(ctx.state_file, "0600")
                else
                    ctx.warn("could not promote recovered state file: " .. tostring(rename_err))
                end
            elseif rec_err and not rec_missing then
                ctx.warn("ignoring invalid temp sticky state: " .. rec_err)
            end
        end
    end
    local filtered, invalid_workspaces = core.filter_state(ctx.state, ctx.config.cycle)
    ctx.state = filtered
    for _, key in ipairs(invalid_workspaces) do
        ctx.warn("saved layout for workspace " .. key .. " is no longer configured; removed")
    end
    if #invalid_workspaces > 0 then
        persist(ctx)
    end
    for key, layout in pairs(ctx.state) do
        local kind, identity = core.state_kind(key)
        if kind == "id" then
            apply_id(ctx, tonumber(identity), layout)
        elseif kind == "name" then
            local workspace, count = find_named_workspace(ctx, identity)
            if count > 1 then
                ctx.warn(
                    "workspace name '" .. identity .. "' matches more than one workspace; skipped"
                )
            elseif workspace then
                apply_to_object(ctx, workspace, layout)
            end
        end
    end
end

function Swap.setup(opts)
    opts = opts or {}

    -- Hyprland injects `hl` as a global into the config runtime, and required
    -- modules share it. Default to that global; opts.hl overrides it (used by
    -- the tests, and available for advanced setups).
    local hl = opts.hl or _G.hl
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

    local state_file = state_ok and (state_dir .. "/layouts") or nil
    local ctx = {
        hl = hl,
        warn = warn,
        config = config,
        valid_lua = valid_lua,
        notify = notify,
        engine = engine,
        signal = signal,
        home = home,
        state_ok = state_ok,
        state_file = state_file,
        state_temp_file = state_ok and (state_file .. ".tmp") or nil,
        state = {}, -- tagged key ("id:2" / "name:coding") -> layout name
    }

    local function cycle()
        cycle_active(ctx, core.next_layout)
    end

    local function cycle_prev()
        cycle_active(ctx, core.prev_layout)
    end

    local function set(layout)
        return set_active(ctx, layout)
    end

    local function reset()
        return reset_active(ctx)
    end

    -- Same closures as the keybinds. Waybar on-click / on-click-right /
    -- on-click-middle reach them via `hyprctl eval`.
    Swap.cycle = cycle
    Swap.cycle_prev = cycle_prev
    Swap.set = set
    Swap.reset = reset

    -- Runtime layout changes are dropped on reload, so re-apply saved layouts on
    -- setup when sticky is enabled. Named entries with no live object stay pending.
    if sticky then
        restore_sticky_state(ctx)
    end

    local function on_signal_waybar()
        signal_waybar(ctx)
    end

    hl.bind(modifier .. " + " .. bind_key, cycle)
    local prev_key = opts.prev_key or config.prev_key
    if prev_key then
        local prev_modifier = opts.prev_mod or config.prev_mod or (modifier .. " + ALT")
        hl.bind(prev_modifier .. " + " .. prev_key, cycle_prev)
    end
    local reset_key = opts.reset_key or config.reset_key
    if reset_key then
        local reset_modifier = opts.reset_mod or config.reset_mod or (modifier .. " + CTRL + ALT")
        hl.bind(reset_modifier .. " + " .. reset_key, reset)
    end
    if sticky then
        -- Re-apply after Hyprland creates or activates a window, since the
        -- default layout can replace the startup rule during app launch.
        -- workspace.created applies pending named entries once the object exists.
        hl.on("workspace.created", function(workspace)
            restore_workspace(ctx, workspace)
        end)
        hl.on("workspace.active", function(workspace)
            restore_workspace(ctx, workspace or hl.get_active_workspace())
            signal_waybar(ctx)
        end)
        hl.on("window.open", function()
            if restore_workspace(ctx, hl.get_active_workspace()) then
                signal_waybar(ctx)
            end
        end)
    else
        hl.on("workspace.active", on_signal_waybar)
    end
    hl.on("monitor.focused", on_signal_waybar)
end

return Swap
