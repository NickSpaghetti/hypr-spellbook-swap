#!/bin/bash
# Contract tests for scripts/waybar-layout.sh against stubbed hyprctl JSON.
# Verifies that valid JSON emits valid Waybar JSON (exit 0) and that missing,
# null, empty, renamed, or failed hyprctl responses exit non-zero with a clear
# error on stderr.
set -euo pipefail

repo="$(cd "$(dirname "$0")/.." && pwd)"
tmpdir="$(mktemp -d)"
trap 'rm -rf "$tmpdir"' EXIT

stub_bin="$tmpdir/bin"
xdg_config="$tmpdir/xdg"
mkdir -p "$stub_bin" "$xdg_config/hypr"
ln -s "$repo/src" "$xdg_config/hypr/hypr-spellbook-swap"

cat > "$stub_bin/hyprctl" <<'EOF'
#!/bin/bash
if [ "${STUB_HYPRCTL_FAIL:-0}" = "1" ]; then
    exit 1
fi
printf '%s\n' "${STUB_HYPRCTL_JSON:-}"
EOF
chmod +x "$stub_bin/hyprctl"

passed=0
failed=0

pass() {
    passed=$((passed + 1))
}

fail() {
    printf '  not ok: %s\n' "$1" >&2
    failed=$((failed + 1))
}

run_case() {
    local name="$1"
    local expect_ok="$2"
    local json="$3"
    local fail_hyprctl="${4:-0}"
    local out_file="$tmpdir/out"
    local err_file="$tmpdir/err"
    local rc=0

    PATH="$stub_bin:$PATH" \
        HOME="$tmpdir/empty-home" \
        XDG_CONFIG_HOME="$xdg_config" \
        SBS_WAYBAR_CONFIG="" \
        STUB_HYPRCTL_JSON="$json" \
        STUB_HYPRCTL_FAIL="$fail_hyprctl" \
        "$repo/scripts/waybar-layout.sh" >"$out_file" 2>"$err_file" || rc=$?

    if [ "$expect_ok" = "1" ]; then
        if [ "$rc" -ne 0 ]; then
            fail "$name: expected exit 0, got $rc (stderr: $(cat "$err_file"))"
            return
        fi
        if ! jq -er '(.text | strings | length > 0) and (.tooltip | strings | length > 0) and (.class | strings | length > 0)' <"$out_file" >/dev/null; then
            fail "$name: output is not valid Waybar JSON: $(cat "$out_file")"
            return
        fi
        pass
    else
        if [ "$rc" -eq 0 ]; then
            fail "$name: expected non-zero exit, got 0 (stdout: $(cat "$out_file"))"
            return
        fi
        if [ ! -s "$err_file" ]; then
            fail "$name: expected diagnostic on stderr, got empty stderr"
            return
        fi
        pass
    fi
}

run_case "valid tiledLayout" 1 '{"id":1,"tiledLayout":"scrolling"}'
run_case "null tiledLayout" 0 '{"id":1,"tiledLayout":null}'
run_case "missing/renamed tiledLayout" 0 '{"id":1,"layout":"scrolling"}'
run_case "empty tiledLayout" 0 '{"id":1,"tiledLayout":""}'
run_case "non-string tiledLayout" 0 '{"id":1,"tiledLayout":42}'
run_case "hyprctl failure" 0 '' 1

printf '%d passed, %d failed\n' "$passed" "$failed"
if [ "$failed" -gt 0 ]; then
    exit 1
fi
