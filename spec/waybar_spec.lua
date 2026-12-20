-- Unit tests for src/waybar.lua (the JSON-object encoder used to emit Waybar
-- state) plus an end-to-end check of src/waybar_emit.lua. Run via `make test`.
local ok = dofile("spec/support.lua")
local waybar = dofile("src/waybar.lua")

-- basic object, keys sorted for deterministic output
ok.eq(
    waybar.encode({ text = "D", tooltip = "Layout: Dwindle" }),
    '{"text":"D","tooltip":"Layout: Dwindle"}'
)
ok.eq(waybar.encode({ b = "2", a = "1" }), '{"a":"1","b":"2"}')

-- string escaping: backslash escaped before quote, both survive
ok.eq(waybar.encode({ text = 'a"b\\c' }), '{"text":"a\\"b\\\\c"}')

-- control characters use their short escapes (real tab -> \t) or \uXXXX
ok.eq(waybar.encode({ text = "tab\there" }), '{"text":"tab\\there"}')
ok.eq(waybar.encode({ text = "a\0b\31c" }), '{"text":"a\\u0000b\\u001fc"}')
ok.eq(waybar.encode({ text = "plain ascii" }), '{"text":"plain ascii"}')

local function run_cmd(cmd)
    local out_file = os.tmpname()
    local err_file = os.tmpname()
    local a, _, c = os.execute(cmd .. " >'" .. out_file .. "' 2>'" .. err_file .. "'")
    local code
    if type(a) == "number" then
        code = math.floor(a / 256)
    elseif a == true then
        code = 0
    else
        code = c
    end
    local fo = io.open(out_file, "r")
    local out = fo and fo:read("*a") or ""
    if fo then
        fo:close()
    end
    local fe = io.open(err_file, "r")
    local err = fe and fe:read("*a") or ""
    if fe then
        fe:close()
    end
    os.remove(out_file)
    os.remove(err_file)
    return code, out, err
end

-- end-to-end (fallback): with no persisted config under HOME, emit uses
-- layouts.lua defaults. dwindle icon is U+E900 = bytes \238\164\128.
local empty_home = os.tmpname()
os.remove(empty_home)
local code0, output, err0 =
    run_cmd("HOME='" .. empty_home .. "' SBS_WAYBAR_CONFIG='' lua src/waybar_emit.lua dwindle")
ok.eq(code0, 0)
ok.eq(output, '{"class":"dwindle","text":"\238\164\128","tooltip":"Layout: Dwindle"}')
ok.eq(err0, "")

-- monocle uses its bundled U+E903 glyph (\238\164\131) and default label
local code_monocle, out_monocle, err_monocle =
    run_cmd("HOME='" .. empty_home .. "' SBS_WAYBAR_CONFIG='' lua src/waybar_emit.lua monocle")
ok.eq(code_monocle, 0)
ok.eq(out_monocle, '{"class":"monocle","text":"\238\164\131","tooltip":"Layout: Monocle"}')
ok.eq(err_monocle, "")

-- end-to-end (persisted): emit reads the effective v1 config sb.setup wrote
local tmp = os.tmpname()
local wf = io.open(tmp, "w")
wf:write("v1\nicon:dwindle=X\nlabel:dwindle=DW\n")
wf:close()
local code1, out2, err1 =
    run_cmd("SBS_WAYBAR_CONFIG='" .. tmp .. "' lua src/waybar_emit.lua dwindle")
os.remove(tmp)
ok.eq(code1, 0)
ok.eq(out2, '{"class":"dwindle","text":"X","tooltip":"Layout: DW"}')
ok.eq(err1, "")

-- explicit nonexistent SBS_WAYBAR_CONFIG exits 1 with a diagnostic on stderr
local code_missing, _, err_missing =
    run_cmd("SBS_WAYBAR_CONFIG=/nonexistent-sbs lua src/waybar_emit.lua dwindle")
ok.eq(code_missing, 1)
ok.eq(err_missing:find("cannot open waybar config", 1, true) ~= nil, true)

-- corrupt SBS_WAYBAR_CONFIG exits 1 with path:line: reason on stderr
local bad_tmp = os.tmpname()
local bf = io.open(bad_tmp, "w")
bf:write("v1\nnot-a-valid-line\n")
bf:close()
local code_bad, _, err_bad =
    run_cmd("SBS_WAYBAR_CONFIG='" .. bad_tmp .. "' lua src/waybar_emit.lua dwindle")
os.remove(bad_tmp)
ok.eq(code_bad, 1)
ok.eq(err_bad:find(bad_tmp .. ":2: missing '=' separator", 1, true) ~= nil, true)

-- missing layout argument exits 2 with a usage message on stderr
local code_usage, _, err_usage = run_cmd("lua src/waybar_emit.lua")
ok.eq(code_usage, 2)
ok.eq(err_usage:find("usage:", 1, true) ~= nil, true)

ok.done()
