-- Unit tests for core.lua (pure logic). Run via `make test`, i.e.
-- `lua spec/core_spec.lua` from the repo root, so both files load by path.
local ok = dofile("spec/support.lua")
local core = dofile("src/core.lua")

local mock_layout_config = {
    default = "scrolling",
    cycle = { "scrolling", "dwindle", "lua:grid" },
    icons = { scrolling = "S", dwindle = "D", ["lua:grid"] = "G" },
    labels = { scrolling = "Scrolling", dwindle = "Dwindle", ["lua:grid"] = "Grid" },
}

ok.eq(core.next_layout(mock_layout_config, "scrolling"), "dwindle")
ok.eq(core.next_layout(mock_layout_config, "dwindle"), "lua:grid")
ok.eq(core.next_layout(mock_layout_config, "grid"), "scrolling") -- wrap; custom layout reported bare
ok.eq(core.next_layout(mock_layout_config, "unknown"), "scrolling") -- unknown -> default
ok.eq(core.prev_layout(mock_layout_config, "scrolling"), "lua:grid") -- reverse wrap
ok.eq(core.prev_layout(mock_layout_config, "dwindle"), "scrolling")
ok.eq(core.prev_layout(mock_layout_config, "grid"), "dwindle")
ok.eq(core.prev_layout(mock_layout_config, "unknown"), "scrolling") -- unknown -> default
ok.eq(core.prev_layout({ default = "dwindle", cycle = { "dwindle" } }, "dwindle"), "dwindle")
ok.eq(core.layout_matches("dwindle", "dwindle"), true)
ok.eq(core.layout_matches("lua:grid", "grid"), true)
ok.eq(core.layout_matches("lua:grid", "lua:grid"), true)
ok.eq(core.layout_matches("lua:grid", "dwindle"), false)
local matched_name, matched_pos = core.match_key(mock_layout_config.cycle, "grid")
ok.eq(matched_name, "lua:grid")
ok.eq(matched_pos, 3)
-- duplicate entries advance from the first match (single-pass consistency)
ok.eq(
    core.next_layout(
        { default = "scrolling", cycle = { "dwindle", "master", "dwindle" } },
        "dwindle"
    ),
    "master"
)
ok.eq(core.resolve_flag(nil, nil), false)
ok.eq(core.resolve_flag(true, false), true)
ok.eq(core.resolve_flag(nil, true), true)
ok.eq(core.icon_key(mock_layout_config, "grid"), "lua:grid")
ok.eq(core.icon_key({}, "grid"), "lua:grid")

-- waybar_state returns a plain table (the edge serializes it to JSON, C4)
local waybar = core.waybar_state(mock_layout_config, "dwindle")
ok.eq(waybar.text, "D")
ok.eq(waybar.tooltip, "Layout: Dwindle")
ok.eq(waybar.class, "dwindle")

local custom_waybar = core.waybar_state(mock_layout_config, "lua:grid")
ok.eq(custom_waybar.class, "grid")

-- unknown layout: fall back to "?" icon and the bare name in the tooltip
local unknown = core.waybar_state(mock_layout_config, "unknown")
ok.eq(unknown.text, "?")
ok.eq(unknown.tooltip, "Layout: unknown")
ok.eq(unknown.class, "unknown")

ok.eq(core.valid_workspace_name("coding"), true)
ok.eq(core.valid_workspace_name("Better anime"), true)
ok.eq(core.valid_workspace_name("special:magic"), true)
ok.eq(core.valid_workspace_name("w[tv1]"), false)
ok.eq(core.valid_workspace_name("m:desc:x"), false)
ok.eq(core.valid_workspace_name("+1"), false)
ok.eq(core.valid_workspace_name("n[s:a]"), false)
ok.eq(core.valid_workspace_name("previous"), false)
ok.eq(core.valid_workspace_name("2"), false)
ok.eq(core.valid_workspace_name(""), false)

local long = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" -- 65
ok.eq(#long, 65)
ok.eq(core.valid_workspace_name(long), true)

ok.eq(core.persist_key({ id = 2, name = "2" }), "id:2")
ok.eq(core.persist_key({ id = 5, name = "coding" }), "name:coding")
ok.eq(core.persist_key({ id = -98, name = "special:magic", special = true }), "name:special:magic")

local saved_state = { ["id:2"] = "dwindle", ["name:coding"] = "scrolling" }
ok.eq(core.saved_layout(saved_state, { id = 5, name = "coding" }), "scrolling")
ok.eq(core.saved_layout(saved_state, { id = 2, name = "2" }), "dwindle")

local put = {}
core.put_saved(put, { id = 5, name = "coding" }, "scrolling")
ok.eq(put["name:coding"], "scrolling")
ok.eq(put["id:5"], nil)
core.put_saved(put, { id = 5, name = "5" }, "dwindle")
ok.eq(put["id:5"], "dwindle")
ok.eq(put["name:coding"], "scrolling")
ok.eq(put["name:5"], nil)
ok.eq(core.clear_saved(put, { id = 5, name = "5" }), true)
ok.eq(put["id:5"], nil)
ok.eq(put["name:coding"], "scrolling")
ok.eq(core.clear_saved(put, { id = 5, name = "5" }), false)
ok.eq(core.clear_saved(put, { id = 9, name = "coding" }), true)
ok.eq(put["name:coding"], nil)

ok.eq(core.path_is_safe("/tmp/hypr-spellbook-swap"), true)
ok.eq(core.path_is_safe("/tmp/foo'bar"), false)

-- v1 state format: round-trips and structured parse errors
ok.eq(core.serialize_state({}), "v1\n")
ok.eq(core.serialize_state({ ["bad-key"] = "dwindle" }), "v1\n")

local parsed, parse_err = core.parse_state(core.serialize_state({ ["id:2"] = "dwindle" }))
ok.eq(parse_err, nil)
ok.eq(parsed["id:2"], "dwindle")

local mixed, mixed_err = core.parse_state(core.serialize_state({
    ["id:2"] = "dwindle",
    ["name:coding"] = "scrolling",
    ["name:browser"] = "lua:grid",
}))
ok.eq(mixed_err, nil)
ok.eq(mixed["id:2"], "dwindle")
ok.eq(mixed["name:coding"], "scrolling")
ok.eq(mixed["name:browser"], "lua:grid")

local _, empty_err = core.parse_state("")
ok.eq(empty_err.line, 1)
local _, no_header = core.parse_state("id:2=dwindle\n")
ok.eq(no_header.line, 1)
local _, wrong_ver = core.parse_state("v2\nid:2=dwindle\n")
ok.eq(wrong_ver.line, 1)
local _, crlf_err = core.parse_state("v1\r\nid:2=dwindle\r\n")
ok.eq(crlf_err.line, 1)
local _, invalid = core.parse_state("v1\nnot-state\n")
ok.eq(invalid.line, 2)
local _, untagged = core.parse_state("v1\n2=dwindle\n")
ok.eq(untagged.line, 2)
local _, bad_id = core.parse_state("v1\nid:0=dwindle\n")
ok.eq(bad_id.line, 2)
local _, neg_id = core.parse_state("v1\nid:-1=dwindle\n")
ok.eq(neg_id.line, 2)
local _, sci_id = core.parse_state("v1\nid:1e2=dwindle\n")
ok.eq(sci_id.line, 2)
local _, selector_name = core.parse_state("v1\nname:w[tv1]=dwindle\n")
ok.eq(selector_name.line, 2)
local _, monitor_name = core.parse_state("v1\nname:m:desc:x=dwindle\n")
ok.eq(monitor_name.line, 2)
local _, relative_name = core.parse_state("v1\nname:+1=dwindle\n")
ok.eq(relative_name.line, 2)
local _, prefix_name = core.parse_state("v1\nname:n[s:a]=dwindle\n")
ok.eq(prefix_name.line, 2)
local _, dup_err = core.parse_state("v1\nid:2=dwindle\nid:2=scrolling\n")
ok.eq(dup_err.line, 3)
ok.eq(dup_err.reason, "duplicate key 'id:2'")
ok.eq(core.format_parse_error("/tmp/layouts", dup_err), "/tmp/layouts:3: duplicate key 'id:2'")

local special_parsed, special_err = core.parse_state("v1\nname:special:magic=scrolling\n")
ok.eq(special_err, nil)
ok.eq(special_parsed["name:special:magic"], "scrolling")

local filtered, state_dropped =
    core.filter_state({ ["id:2"] = "dwindle", ["id:3"] = "removed" }, mock_layout_config.cycle)
ok.eq(filtered["id:2"], "dwindle")
ok.eq(filtered["id:3"], nil)
ok.eq(#state_dropped, 1)
ok.eq(state_dropped[1], "id:3")
-- is_lua_layout: only "lua:" names are custom
ok.eq(core.is_lua_layout("lua:grid"), true)
ok.eq(core.is_lua_layout("dwindle"), false)

-- valid_lua_layouts: register keys (as lua:) + declared lua: extras; no built-ins
local valid_lua = core.valid_lua_layouts({ grid = {} }, { "lua:foo" })
ok.eq(valid_lua["lua:grid"], true)
ok.eq(valid_lua["lua:foo"], true)
ok.eq(valid_lua.dwindle, nil)

-- filter_cycle: bare names always kept; only unregistered lua: entries dropped
local kept, dropped =
    core.filter_cycle({ "scrolling", "master", "lua:grid", "lua:nope" }, valid_lua)
ok.eq(#kept, 3)
ok.eq(kept[1], "scrolling")
ok.eq(kept[2], "master")
ok.eq(kept[3], "lua:grid")
ok.eq(#dropped, 1)
ok.eq(dropped[1], "lua:nope")

-- serialize_waybar_config / parse_waybar_config round-trip icons/labels as v1 data
local dumped, ser_err = core.serialize_waybar_config({
    icons = { ["lua:grid"] = "\238\164\132", scrolling = "S" },
    labels = { scrolling = "Scrolling = 1" },
})
ok.eq(ser_err, nil)
local roundtrip, rt_err = core.parse_waybar_config(dumped)
ok.eq(rt_err, nil)
ok.eq(roundtrip.icons["lua:grid"], "\238\164\132")
ok.eq(roundtrip.icons.scrolling, "S")
ok.eq(roundtrip.labels.scrolling, "Scrolling = 1")

local _, wb_no_header = core.parse_waybar_config("icon:dwindle=D\n")
ok.eq(wb_no_header.line, 1)
local _, wb_dup = core.parse_waybar_config("v1\nicon:dwindle=D\nicon:dwindle=X\n")
ok.eq(wb_dup.line, 3)
ok.eq(wb_dup.reason, "duplicate key 'icon:dwindle'")
local _, wb_bad_val = core.serialize_waybar_config({ icons = {}, labels = { a = "bad\nline" } })
ok.eq(wb_bad_val ~= nil, true)

-- icon_and_label: glyph + label, falling back to "?" and the raw name
local mock = { icons = { dwindle = "D" }, labels = { dwindle = "Dwindle" } }
local icon, label = core.icon_and_label(mock, "dwindle")
ok.eq(icon, "D")
ok.eq(label, "Dwindle")
local micon, mlabel = core.icon_and_label(mock, "mystery")
ok.eq(micon, "?")
ok.eq(mlabel, "mystery")

-- shell_quote and valid_waybar_signal protect /bin/sh -c command strings
ok.eq(core.shell_quote("Dwindle"), "'Dwindle'")
ok.eq(core.shell_quote("it's $5 $(id)"), "'it'\\''s $5 $(id)'")
ok.eq(core.valid_waybar_signal(8), true)
ok.eq(core.valid_waybar_signal(0), true)
ok.eq(core.valid_waybar_signal(30), true)
ok.eq(core.valid_waybar_signal(-1), false)
ok.eq(core.valid_waybar_signal(31), false)
ok.eq(core.valid_waybar_signal(8.5), false)
ok.eq(core.valid_waybar_signal("8; id"), false)

-- notify-send body is the label only. The PUA glyph is a Waybar/font thing;
-- swaync will not load hypr-spellbook-swap-layouts, so putting it next to the
-- name is a tofu box. -i is the image; omitted when no file was installed.
ok.eq(
    core.notify_send_cmd("Dwindle"),
    "notify-send -t 1500 -a hypr-spellbook-swap 'Layout' 'Dwindle'"
)
ok.eq(
    core.notify_send_cmd("Dwindle", "'/tmp/dwindle.svg'"),
    "notify-send -t 1500 -a hypr-spellbook-swap -i '/tmp/dwindle.svg' 'Layout' 'Dwindle'"
)
ok.eq(
    core.notify_send_cmd('Costs $5 "ok" $(id)'),
    "notify-send -t 1500 -a hypr-spellbook-swap 'Layout' 'Costs $5 \"ok\" $(id)'"
)

ok.done()
