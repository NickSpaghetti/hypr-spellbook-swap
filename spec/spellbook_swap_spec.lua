-- Unit tests for spellbook_swap.lua against a fake `hl` and a temp state dir.
-- Run via `make test`, i.e. `lua spec/spellbook_swap_spec.lua` from the repo root.
local ok = dofile("spec/support.lua")

local mock_layout_config = {
    default = "scrolling",
    cycle = { "scrolling", "dwindle", "lua:grid" },
    icons = { scrolling = "S", dwindle = "D", ["lua:grid"] = "G" },
    labels = { scrolling = "Scrolling", dwindle = "Dwindle", ["lua:grid"] = "Grid" },
}

-- Fresh fake `hl` that records everything the glue asks Hyprland to do. The
-- fake is passed to setup via opts.hl, so no global is touched.
local function fake_hl(tiled_layout, applies_rules, extra)
    extra = extra or {}
    local ws = extra.workspace
        or {
            id = extra.id or 2,
            name = extra.name or "2",
            special = extra.special or false,
            config_name = extra.config_name,
            tiled_layout = tiled_layout,
        }
    ws.tiled_layout = tiled_layout
    local extras = extra.workspaces or {}
    local calls = {
        exec = {},
        rules = {},
        notifications = {},
        binds = {},
        events = {},
        registered = {},
        timers = {},
        workspace = ws,
    }
    calls.hl = {
        get_active_workspace = function()
            return ws
        end,
        get_workspaces = function()
            local list = { ws }
            for i = 1, #extras do
                list[#list + 1] = extras[i]
            end
            return list
        end,
        exec_cmd = function(cmd)
            calls.exec[#calls.exec + 1] = cmd
        end,
        workspace_rule = function(rule)
            calls.rules[#calls.rules + 1] = rule
            if applies_rules then
                ws.tiled_layout = rule.layout
            end
        end,
        notification = {
            create = function(spec)
                calls.notifications[#calls.notifications + 1] = spec
            end,
        },
        bind = function(combo, fn)
            calls.binds[#calls.binds + 1] = { combo = combo, fn = fn }
        end,
        on = function(event, fn)
            calls.events[#calls.events + 1] = { event = event, fn = fn }
        end,
        layout = {
            register = function(name, provider)
                calls.registered[name] = provider
            end,
        },
        timer = function(fn)
            calls.timers[#calls.timers + 1] = fn
            return { set_enabled = function() end }
        end,
    }
    if extra.no_get_workspaces then
        calls.hl.get_workspaces = nil
    end
    return calls
end

local function last(list)
    return list[#list]
end

local function contains(list, needle)
    for _, value in ipairs(list) do
        if value == needle then
            return true
        end
    end
    return false
end

local function event_fn(calls, name)
    for _, item in ipairs(calls.events) do
        if item.event == name then
            return item.fn
        end
    end
    return nil
end

local function rule_workspaces(calls)
    local out = {}
    for i = 1, #calls.rules do
        out[i] = calls.rules[i].workspace
    end
    return out
end

local function fresh_state_dir()
    local path = os.tmpname() -- creates a temp file; we want a fresh dir path
    os.remove(path)
    return path .. ".sbs"
end

local function noop() end

local core = dofile("src/core.lua")
local sb = dofile("src/spellbook_swap.lua")

local shared_dir = fresh_state_dir()

-- 1) setup wires a bind + the workspace/monitor events, and registers the
--    bundled custom layout by default (no explicit register passed)
local calls = fake_hl("scrolling")
sb.setup({ hl = calls.hl, layouts = mock_layout_config, state_dir = shared_dir, notify = false })
ok.eq(#calls.binds, 1)
ok.eq(calls.binds[1].combo, "SUPER + L")
ok.eq(sb.cycle, calls.binds[1].fn)
ok.eq(#calls.events, 2)
ok.eq(calls.registered.grid ~= nil, true)

-- cycle() switches the workspace to the NEXT layout via a workspace rule, with
-- the id as a string
local cycle = last(calls.binds).fn
cycle()
ok.eq(last(calls.rules).workspace, "2")
ok.eq(last(calls.rules).layout, "dwindle")

-- 2) notify=false records no notification
ok.eq(#calls.notifications, 0)

-- 3) engine="sway" emits a notify-send exec, not an hl notification
calls = fake_hl("scrolling")
sb.setup({
    hl = calls.hl,
    layouts = mock_layout_config,
    state_dir = shared_dir,
    notify = true,
    notification_engine = "sway",
})
last(calls.binds).fn()
local icon_svg = os.getenv("HOME") .. "/.local/share/hypr-spellbook-swap/icons/dwindle.svg"
local notify_cmd = "notify-send -t 1500 -a hypr-spellbook-swap -i '"
    .. icon_svg
    .. "' 'Layout' 'Dwindle'"
ok.eq(contains(calls.exec, notify_cmd), true)
ok.eq(#calls.notifications, 0)

-- 4) engine="hyprland" (default) calls hl.notification.create
calls = fake_hl("scrolling")
sb.setup({ hl = calls.hl, layouts = mock_layout_config, state_dir = shared_dir, notify = true })
last(calls.binds).fn()
ok.eq(#calls.notifications, 1)

-- 5) register = {} disables custom-layout registration (warn silenced: with no
--    grid registered, lua:grid in the mock cycle is legitimately dropped)
local none = fake_hl("scrolling")
sb.setup({
    hl = none.hl,
    warn = noop,
    layouts = mock_layout_config,
    state_dir = shared_dir,
    register = {},
    notify = false,
})
ok.eq(next(none.registered), nil)

-- 6) setup with no hl (opts.hl absent and no global) errors clearly
ok.eq(
    pcall(function()
        sb.setup({ layouts = mock_layout_config, state_dir = shared_dir })
    end),
    false
)

-- 7) opts.cycle overrides the config's cycle
local override = fake_hl("scrolling")
sb.setup({
    hl = override.hl,
    layouts = mock_layout_config,
    state_dir = shared_dir,
    cycle = { "scrolling", "master" },
    notify = false,
})
last(override.binds).fn()
ok.eq(last(override.rules).layout, "master")

-- 8) an unregistered lua: layout in the cycle is dropped with a warning; bare
--    names are always kept
local a1warn = {}
local a1 = fake_hl("scrolling")
sb.setup({
    hl = a1.hl,
    warn = function(m)
        a1warn[#a1warn + 1] = m
    end,
    layouts = mock_layout_config,
    state_dir = shared_dir,
    cycle = { "scrolling", "lua:nope", "dwindle" },
    notify = false,
})
last(a1.binds).fn() -- "lua:nope" dropped: scrolling -> dwindle
ok.eq(last(a1.rules).layout, "dwindle")
ok.eq(#a1warn, 1)

-- 9) verify_applied warns when the layout does not actually take (readback differs)
local bwarn = {}
local bv = fake_hl("scrolling") -- get_active_workspace always reports "scrolling"
sb.setup({
    hl = bv.hl,
    warn = function(m)
        bwarn[#bwarn + 1] = m
    end,
    layouts = mock_layout_config,
    state_dir = shared_dir,
    notify = false,
})
last(bv.binds).fn() -- requests "dwindle"; the fake still reports "scrolling"
last(bv.timers)() -- fire the deferred read-back check
ok.eq(#bwarn, 1)

-- 10) sticky: cycle persists state, and a fresh setup re-applies it
local sticky_dir = fresh_state_dir()
local first = fake_hl("scrolling", true)
sb.setup({
    hl = first.hl,
    layouts = mock_layout_config,
    state_dir = sticky_dir,
    sticky = true,
    notify = false,
})
last(first.binds).fn() -- ws 2 -> dwindle; persistence waits for read-back
last(first.timers)()
local sticky_saved = io.open(sticky_dir .. "/layouts", "r")
ok.eq(sticky_saved:read("*a"), "v1\nid:2=dwindle\n")
sticky_saved:close()
local second = fake_hl("scrolling", true)
sb.setup({
    hl = second.hl,
    layouts = mock_layout_config,
    state_dir = sticky_dir,
    sticky = true,
    notify = false,
})
ok.eq(second.rules[1].workspace, "2")
ok.eq(second.rules[1].layout, "dwindle")
event_fn(second, "workspace.active")()
ok.eq(#second.rules, 1)

-- 11) setup persists the effective (merged) icons/labels as a v1 data file
local pdir = fresh_state_dir()
local pv = fake_hl("scrolling")
sb.setup({
    hl = pv.hl,
    layouts = mock_layout_config,
    state_dir = pdir,
    icons = { ["lua:my-foo"] = "F" },
    notify = false,
})
local wf_handle = io.open(pdir .. "/waybar", "r")
local persisted, persisted_err = core.parse_waybar_config(wf_handle:read("*a"))
wf_handle:close()
ok.eq(persisted_err, nil)
ok.eq(persisted.icons["lua:my-foo"], "F")
ok.eq(persisted.icons.scrolling, "S")
os.execute('rm -rf "' .. pdir .. '"')

-- 12) an interrupted atomic write can be recovered from a valid temp file
local recovery_dir = fresh_state_dir()
os.execute('mkdir -p "' .. recovery_dir .. '"')
local recovery_file = io.open(recovery_dir .. "/layouts.tmp", "w")
recovery_file:write("v1\nid:2=dwindle\n")
recovery_file:close()
local recovered = fake_hl("scrolling")
sb.setup({
    hl = recovered.hl,
    layouts = mock_layout_config,
    state_dir = recovery_dir,
    sticky = true,
    notify = false,
})
ok.eq(recovered.rules[1].workspace, "2")
ok.eq(recovered.rules[1].layout, "dwindle")
local promoted = io.open(recovery_dir .. "/layouts", "r")
ok.eq(promoted:read("*a"), "v1\nid:2=dwindle\n")
promoted:close()
os.execute('rm -rf "' .. recovery_dir .. '"')

-- 13) saved layouts removed from the cycle are dropped and the file is cleaned
local invalid_state_dir = fresh_state_dir()
os.execute('mkdir -p "' .. invalid_state_dir .. '"')
local invalid_state_file = io.open(invalid_state_dir .. "/layouts", "w")
invalid_state_file:write("v1\nid:2=removed\n")
invalid_state_file:close()
local invalid_state = fake_hl("scrolling")
sb.setup({
    hl = invalid_state.hl,
    warn = noop,
    layouts = mock_layout_config,
    state_dir = invalid_state_dir,
    sticky = true,
    notify = false,
})
ok.eq(#invalid_state.rules, 0)
local cleaned = io.open(invalid_state_dir .. "/layouts", "r")
ok.eq(cleaned:read("*a"), "v1\n")
cleaned:close()
os.execute('rm -rf "' .. invalid_state_dir .. '"')

-- 14) named workspace in the file is pending until a live object exists; apply
--     uses the resolved numeric id, never the file name
local pending_dir = fresh_state_dir()
os.execute('mkdir -p "' .. pending_dir .. '"')
local pending_file = io.open(pending_dir .. "/layouts", "w")
pending_file:write("v1\nname:coding=scrolling\n")
pending_file:close()
local pending = fake_hl("dwindle")
sb.setup({
    hl = pending.hl,
    warn = noop,
    layouts = mock_layout_config,
    state_dir = pending_dir,
    sticky = true,
    notify = false,
})
ok.eq(#pending.rules, 0)
event_fn(pending, "window.open")()
ok.eq(#pending.rules, 0)
event_fn(pending, "workspace.created")({
    id = 7,
    name = "coding",
    tiled_layout = "dwindle",
})
ok.eq(#pending.rules, 1)
ok.eq(pending.rules[1].workspace, "7")
ok.eq(pending.rules[1].layout, "scrolling")
ok.eq(contains(rule_workspaces(pending), "coding"), false)
ok.eq(contains(rule_workspaces(pending), "name:coding"), false)
os.execute('rm -rf "' .. pending_dir .. '"')

-- 15) cycling a named live workspace persists name: and reapplies by id
local named_dir = fresh_state_dir()
local named = fake_hl("scrolling", true, { id = 5, name = "coding" })
sb.setup({
    hl = named.hl,
    layouts = mock_layout_config,
    state_dir = named_dir,
    sticky = true,
    notify = false,
})
last(named.binds).fn()
last(named.timers)()
local named_file = io.open(named_dir .. "/layouts", "r")
ok.eq(named_file:read("*a"), "v1\nname:coding=dwindle\n")
named_file:close()
local named2 = fake_hl("scrolling", true, { id = 5, name = "coding" })
sb.setup({
    hl = named2.hl,
    layouts = mock_layout_config,
    state_dir = named_dir,
    sticky = true,
    notify = false,
})
ok.eq(named2.rules[1].workspace, "5")
ok.eq(named2.rules[1].layout, "dwindle")
os.execute('rm -rf "' .. named_dir .. '"')

-- 16) special workspace applies via the object's config_name, not a negative id
local special_dir = fresh_state_dir()
local special = fake_hl("scrolling", true, {
    id = -98,
    name = "special:magic",
    special = true,
    config_name = "special:magic",
})
sb.setup({
    hl = special.hl,
    layouts = mock_layout_config,
    state_dir = special_dir,
    sticky = true,
    notify = false,
})
last(special.binds).fn()
ok.eq(last(special.rules).workspace, "special:magic")
ok.eq(last(special.rules).layout, "dwindle")
last(special.timers)()
local special_file = io.open(special_dir .. "/layouts", "r")
ok.eq(special_file:read("*a"), "v1\nname:special:magic=dwindle\n")
special_file:close()
os.execute('rm -rf "' .. special_dir .. '"')

-- 17) corrupt sticky state file emits a warning with path, line, and reason
local corrupt_dir = fresh_state_dir()
os.execute('mkdir -p "' .. corrupt_dir .. '"')
local corrupt_file = io.open(corrupt_dir .. "/layouts", "w")
corrupt_file:write("v1\nid:2=dwindle\nid:2=scrolling\n")
corrupt_file:close()
local corrupt_warns = {}
local corrupt = fake_hl("scrolling")
sb.setup({
    hl = corrupt.hl,
    warn = function(m)
        corrupt_warns[#corrupt_warns + 1] = m
    end,
    layouts = mock_layout_config,
    state_dir = corrupt_dir,
    sticky = true,
    notify = false,
})
ok.eq(#corrupt.rules, 0)
ok.eq(#corrupt_warns, 1)
ok.eq(corrupt_warns[1]:find(":3: duplicate key 'id:2'", 1, true) ~= nil, true)
os.execute('rm -rf "' .. corrupt_dir .. '"')

-- 18) cycle() warns and does not crash when no active workspace exists
local nil_ws_warns = {}
local nil_ws = fake_hl("scrolling")
nil_ws.hl.get_active_workspace = function()
    return nil
end
sb.setup({
    hl = nil_ws.hl,
    warn = function(m)
        nil_ws_warns[#nil_ws_warns + 1] = m
    end,
    layouts = mock_layout_config,
    state_dir = shared_dir,
    notify = false,
})
last(nil_ws.binds).fn()
ok.eq(#nil_ws.rules, 0)
ok.eq(#nil_ws_warns, 1)

-- 19) cycle() targets an open special workspace when get_active_special_workspace returns it
local sp_active = fake_hl("scrolling")
local special_ws = {
    id = -98,
    name = "special:scratch",
    special = true,
    config_name = "special:scratch",
    tiled_layout = "scrolling",
}
sp_active.hl.get_active_special_workspace = function()
    return special_ws
end
sb.setup({
    hl = sp_active.hl,
    layouts = mock_layout_config,
    state_dir = shared_dir,
    notify = false,
})
last(sp_active.binds).fn()
ok.eq(last(sp_active.rules).workspace, "special:scratch")
ok.eq(last(sp_active.rules).layout, "dwindle")

-- 20) window.open only signals waybar when restore_workspace actually applies a layout
local win_dir = fresh_state_dir()
local win_calls = fake_hl("scrolling", true)
sb.setup({
    hl = win_calls.hl,
    layouts = mock_layout_config,
    state_dir = win_dir,
    sticky = true,
    notify = false,
})
event_fn(win_calls, "window.open")()
ok.eq(#win_calls.exec, 0) -- nothing restored -> no pkill
os.execute('rm -rf "' .. win_dir .. '"')

-- 21) verify_applied still persists if focus moves to another workspace before the timer fires
local fast_dir = fresh_state_dir()
local ws1 = { id = 2, name = "2", special = false, tiled_layout = "scrolling" }
local ws2 = { id = 3, name = "3", special = false, tiled_layout = "scrolling" }
local fast = fake_hl("scrolling", true, { workspace = ws1, workspaces = { ws2 } })
sb.setup({
    hl = fast.hl,
    layouts = mock_layout_config,
    state_dir = fast_dir,
    sticky = true,
    notify = false,
})
last(fast.binds).fn() -- ws1 switches to dwindle
fast.hl.get_active_workspace = function()
    return ws2 -- user switched to ws2 before 100ms timer fires
end
last(fast.timers)()
local fast_file = io.open(fast_dir .. "/layouts", "r")
ok.eq(fast_file:read("*a"), "v1\nid:2=dwindle\n")
fast_file:close()
os.execute('rm -rf "' .. fast_dir .. '"')

-- 22) cycle_prev() steps backward through the cycle and wraps; prev_key binds it
local prev_calls = fake_hl("scrolling", true)
sb.setup({
    hl = prev_calls.hl,
    layouts = mock_layout_config,
    state_dir = shared_dir,
    prev_key = "L",
    notify = false,
})
ok.eq(#prev_calls.binds, 2)
ok.eq(prev_calls.binds[2].combo, "SUPER + ALT + L")
ok.eq(sb.cycle_prev, prev_calls.binds[2].fn)
sb.cycle_prev() -- scrolling -> lua:grid (wrap backward)
ok.eq(last(prev_calls.rules).layout, "lua:grid")
sb.cycle_prev() -- lua:grid -> dwindle
ok.eq(last(prev_calls.rules).layout, "dwindle")

-- 23) set() switches directly to a named layout, resolves bare custom names,
--     and rejects empty or unregistered lua: layouts with a warning
local set_warns = {}
local set_calls = fake_hl("scrolling", true)
sb.setup({
    hl = set_calls.hl,
    warn = function(m)
        set_warns[#set_warns + 1] = m
    end,
    layouts = mock_layout_config,
    state_dir = shared_dir,
    notify = false,
})
ok.eq(sb.set("grid"), true) -- bare custom name resolves to lua:grid
ok.eq(last(set_calls.rules).layout, "lua:grid")
ok.eq(sb.set("master"), true) -- built-in outside cycle still allowed
ok.eq(last(set_calls.rules).layout, "master")
ok.eq(sb.set(""), false)
ok.eq(sb.set("lua:nope"), false)
ok.eq(#set_warns, 2)

-- 24) reset() removes only the active workspace from sticky state, applies
--     config.default without re-persisting, and reset_key binds SUPER+CTRL+ALT+<key>
local reset_dir = fresh_state_dir()
os.execute('mkdir -p "' .. reset_dir .. '"')
local rf = io.open(reset_dir .. "/layouts", "w")
rf:write("v1\nid:2=dwindle\nid:3=lua:grid\n")
rf:close()
local reset_calls = fake_hl("dwindle", true)
sb.setup({
    hl = reset_calls.hl,
    layouts = mock_layout_config,
    state_dir = reset_dir,
    sticky = true,
    reset_key = "L",
    notify = false,
})
ok.eq(#reset_calls.binds, 2)
ok.eq(reset_calls.binds[2].combo, "SUPER + CTRL + ALT + L")
ok.eq(sb.reset, reset_calls.binds[2].fn)
ok.eq(sb.reset(), true)
ok.eq(last(reset_calls.rules).workspace, "2")
ok.eq(last(reset_calls.rules).layout, "scrolling")
local after_reset = io.open(reset_dir .. "/layouts", "r")
ok.eq(after_reset:read("*a"), "v1\nid:3=lua:grid\n")
after_reset:close()
os.execute('rm -rf "' .. reset_dir .. '"')

os.execute('rm -rf "' .. shared_dir .. '" "' .. sticky_dir .. '"')
ok.done()
