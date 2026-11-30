#!/usr/bin/env bash
# Lint + unit tests, exactly as CI runs them. Usage: scripts/test.sh [spec-filter]
set -euo pipefail
cd "$(dirname "$0")/.."

# Hammerspoon embeds Lua 5.4; prefer a 5.4 interpreter if several are installed.
LUA="${LUA:-}"
if [ -z "$LUA" ]; then
    for candidate in lua5.4 lua-5.4 /opt/homebrew/opt/lua@5.4/bin/lua /usr/local/opt/lua@5.4/bin/lua lua; do
        if command -v "$candidate" >/dev/null 2>&1; then LUA="$candidate"; break; fi
    done
fi
[ -n "$LUA" ] || { echo "error: no Lua interpreter found (install Lua 5.4)" >&2; exit 1; }

luacheck --quiet --formatter plain .
"$LUA" tests/run.lua "$@"
