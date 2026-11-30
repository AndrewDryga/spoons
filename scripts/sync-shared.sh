#!/usr/bin/env bash
# Copy the shared modules into every spoon that uses them. Spoons ship as
# self-contained zips, so each needs its own copy; tests fail if one drifts.
set -euo pipefail
cd "$(dirname "$0")/.."

sync() { # sync <module> <spoon>...
    local module="$1"; shift
    for spoon in "$@"; do
        cp "shared/${module}" "Spoons/${spoon}.spoon/${module}"
        echo "synced Spoons/${spoon}.spoon/${module}"
    done
}

sync windows.lua WindowCycle WindowQuickJump
sync spaces.lua WindowCycle WindowManager
