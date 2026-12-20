#!/bin/bash
# Waybar on-click / on-click-right: run cycle() or cycle_prev() inside the
# compositor Lua VM. `hyprctl eval` executes in the live config state, so
# sticky, notify, and the Waybar signal all fire.
set -euo pipefail

case "${1:-next}" in
    next)
        exec hyprctl eval 'require("hypr-spellbook-swap").cycle()'
        ;;
    prev)
        exec hyprctl eval 'require("hypr-spellbook-swap").cycle_prev()'
        ;;
    *)
        printf '[hypr-spellbook-swap] usage: %s [next|prev]\n' "$0" >&2
        exit 2
        ;;
esac
