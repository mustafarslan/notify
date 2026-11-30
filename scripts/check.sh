#!/usr/bin/env bash
# check.sh [--live] — the one command every change runs before it is committed.
#   default: builds every product, runs notify-tests and the plugin hook tests, checks shell syntax
#            and the plugin JSON.
#            Posts no notification and needs no running Notify.app.
#   --live:  also runs scripts/live/mcp_check.py against the built notify. It POSTS REAL NOTIFICATIONS
#            and needs a running Notify.app, so run it only when you expect them.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"

live=0
for a in "$@"; do
    case "$a" in
        --live) live=1 ;;
        -h|--help) sed -n '2,7p' "$0"; exit 0 ;;
        *) echo "check.sh: unknown argument: $a" >&2; exit 2 ;;
    esac
done

step() { printf '\n== %s\n' "$*"; }

step "swift build (all products)"
jobs=${NOTIFY_JOBS:+-j $NOTIFY_JOBS}   # the small build lane runs with NOTIFY_JOBS=6
swift build $jobs

step "notify-tests"
swift run $jobs notify-tests

step "MCP offline (no Notify.app reachable: posts nothing)"
python3 -I scripts/mcp-offline-check.py "$(swift build --show-bin-path)/notify"

step "shell syntax"
shells=$(git ls-files '*.sh')
for f in $shells; do bash -n "$f"; done
if command -v shellcheck >/dev/null; then
    # shellcheck disable=SC2086
    shellcheck -S error $shells
else
    echo "(shellcheck not installed: syntax only)"
fi
echo "ok   $(echo "$shells" | wc -l | tr -d ' ') scripts"

step "plugin hook tests"
plugin/tests/needs-you-test.sh

step "plugin JSON"
for f in $(git ls-files '*.json'); do
    python3 -I -c 'import json,sys; json.load(open(sys.argv[1]))' "$f" || { echo "FAIL $f"; exit 1; }
done
echo "ok   $(git ls-files '*.json' | wc -l | tr -d ' ') files"

if [ "$live" = 1 ]; then
    step "MCP live check (posts real notifications)"
    # Aero's GUI self-test needs the focus: a stray banner fails its steps.
    if [ -e "/tmp/aero-selftest-$(id -u).lock" ]; then
        echo "FAIL Aero's GUI self-test is running: not posting notifications now" >&2; exit 1
    fi
    # mcp_check.py prints "ok"/"FAIL" per check and always exits 0, so read its lines.
    out="$(python3 -I scripts/live/mcp_check.py "$(swift build --show-bin-path)/notify" scripts/live/ax-find.applescript)" || true
    echo "$out"
    n_ok=$(grep -c '^ok ' <<<"$out" || true)
    if grep -q '^FAIL' <<<"$out" || [ "$n_ok" -lt 9 ]; then
        echo "FAIL MCP live check ($n_ok of 9 ok)" >&2; exit 1
    fi
fi

printf '\nall checks passed\n'
