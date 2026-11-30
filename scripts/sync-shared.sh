#!/usr/bin/env bash
# Copy shared/windows.lua into every spoon that uses it. Spoons ship as
# self-contained zips, so each needs its own copy; tests fail if one drifts.
set -euo pipefail
cd "$(dirname "$0")/.."

for spoon in WindowCycle WindowQuickJump; do
    cp shared/windows.lua "Spoons/${spoon}.spoon/windows.lua"
    echo "synced Spoons/${spoon}.spoon/windows.lua"
done
