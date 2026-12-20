-- Executable entry for Waybar's custom module: prints the current layout as a
-- JSON object on stdout. Invoked by scripts/waybar-layout.sh with the active
-- tiled layout in arg[1]. Finds its siblings by its own directory so no path
-- is hardcoded.
local function dir_of(path)
    for offset = #path, 1, -1 do
        if path:sub(offset, offset) == "/" then
            return path:sub(1, offset - 1)
        end
    end
    return "."
end

local source = debug.getinfo(1, "S").source
if source:sub(1, 1) == "@" then
    source = source:sub(2)
end
local REPO = dir_of(source)

local core = dofile(REPO .. "/core.lua")
local waybar = dofile(REPO .. "/waybar.lua")

local ENOENT = 2

local function fail(code, message)
    io.stderr:write("[hypr-spellbook-swap] " .. message .. "\n")
    os.exit(code)
end

-- Prefer the effective v1 config sb.setup persisted (so your setup opts --
-- icons, labels -- reach the bar). SBS_WAYBAR_CONFIG overrides the path
-- (tests). Fall back to the shipped defaults only when the default state file
-- does not exist yet (before first setup).
local function load_config()
    local override = os.getenv("SBS_WAYBAR_CONFIG")
    local explicit = override ~= nil and override ~= ""
    local path = explicit and override
        or ((os.getenv("HOME") or "") .. "/.local/state/hypr-spellbook-swap/waybar")

    local file, open_err, errno = io.open(path, "r")
    if not file then
        if not explicit and errno == ENOENT then
            return dofile(REPO .. "/layouts.lua")
        end
        fail(1, "cannot open waybar config: " .. tostring(open_err))
    end

    local content, read_err = file:read("*a")
    file:close()
    if content == nil then
        fail(1, "cannot read waybar config '" .. path .. "': " .. tostring(read_err))
    end

    local parsed, parse_err = core.parse_waybar_config(content)
    if parse_err then
        fail(1, "invalid waybar config: " .. core.format_parse_error(path, parse_err))
    end
    return parsed
end

-- _G.arg (not a bare `arg`) so luacheck doesn't flag the CLI arg table.
local argv = _G.arg or {}
local layout = argv[1]
if type(layout) ~= "string" or layout == "" then
    fail(2, "usage: waybar_emit.lua <tiled_layout>")
end

local wrote, write_err = io.write(waybar.encode(core.waybar_state(load_config(), layout)))
if not wrote then
    fail(1, "cannot write waybar JSON to stdout: " .. tostring(write_err))
end
