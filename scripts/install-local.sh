#!/usr/bin/env bash
# install-local.sh — builds Notify.app and installs it in /Applications for this Mac, then quits
# any running older agent.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
"$root/scripts/build-app.sh" "$root/dist"
# Quit the running agent, under this id or an earlier one (com.example.notify before 0.7.0).
for id in me.mustafarslan.notify com.example.notify; do
  osascript -e "tell application id \"$id\" to quit" >/dev/null 2>&1 || true
done
rm -rf /Applications/Notify.app
cp -R "$root/dist/Notify.app" /Applications/Notify.app
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f /Applications/Notify.app
echo "installed /Applications/Notify.app"
command -v notify >/dev/null 2>&1 && notify --version 2>/dev/null | grep -q '(api 1)' && [ "$(readlink "$(command -v notify)")" = /Applications/Notify.app/Contents/MacOS/notify ] \
  || echo "next: /Applications/Notify.app/Contents/MacOS/notify install-cli   (puts notify on PATH)"
