#!/usr/bin/env bash
# needs-you-switch.sh on [idle] [hold=N] [nowatch] [debug] | off | status — the "Claude needs you"
# switch, ~/.config/notify/needs-you.on. Its words: the kinds to notify, approvals (always) and
# idle; hold=N, the banner's hold in seconds (0 = no banner answers); nowatch, no transcript
# watcher for a "No" in the terminal; debug, the decision log in ~/.config/notify/needs-you.log.
set -euo pipefail
f="$HOME/.config/notify/needs-you.on"
usage() { echo "usage: needs-you-switch.sh on [idle] [hold=N] [nowatch] [debug] | off | status" >&2; exit 2; }
case "${1:-status}" in
  on)  shift; words="approvals"
       for w in "$@"; do
         case "$w" in
           idle|nowatch|debug) words="$words $w" ;;
           hold=[0-9]|hold=[0-9][0-9]|hold=[0-9][0-9][0-9]) words="$words $w" ;;
           *) usage ;;
         esac
       done
       mkdir -p "$(dirname "$f")"; echo "$words" >"$f"
       echo "on: $(cat "$f")" ;;
  off) rm -f "$f"; echo "off" ;;
  status) if [ -f "$f" ]; then echo "on: $(cat "$f")"; else echo "off"; fi ;;
  *) usage ;;
esac
