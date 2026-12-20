#!/bin/bash
# Waybar click handler: run cycle(), cycle_prev(), or reset() inside the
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
    reset)
        exec hyprctl eval 'require("hypr-spellbook-swap").reset()'
        ;;
    *)
        printf '[hypr-spellbook-swap] usage: %s [next|prev|reset]\n' "$0" >&2
        exit 2
        ;;
esac
