#!/bin/bash
# Waybar custom-module exec: print the active workspace's layout as JSON.
# Runs the installed module that `make install` copies into the Hyprland config dir.
set -euo pipefail

module="${XDG_CONFIG_HOME:-$HOME/.config}/hypr/hypr-spellbook-swap"

if ! raw_json="$(hyprctl activeworkspace -j)"; then
    printf '[hypr-spellbook-swap] hyprctl activeworkspace -j failed\n' >&2
    exit 1
fi

if ! tiled_layout="$(printf '%s' "$raw_json" | jq -er '.tiledLayout | strings | select(length > 0)')"; then
    printf '[hypr-spellbook-swap] hyprctl activeworkspace -j missing non-empty string .tiledLayout\n' >&2
    exit 1
fi

exec lua "$module/waybar_emit.lua" "$tiled_layout"
