#!/usr/bin/env bash
# install.sh — installs Notify from its GitHub release:
#   curl -fsSL https://github.com/mustafarslan/notify/releases/latest/download/install.sh | bash
# Downloads Notify.zip, checks its SHA-256, puts Notify.app in /Applications (or ~/Applications when
# /Applications isn't writable), links `notify` into ~/.local/bin, then runs `notify setup`.
# A download through curl isn't marked as coming from the internet, so macOS opens the app without
# a Gatekeeper prompt. macOS still asks you once to allow notifications.
# Options (environment):
#   NOTIFY_VERSION=v0.7.0   a given release instead of the latest
#   NOTIFY_APP_DIR=DIR      where Notify.app goes
#   NOTIFY_NO_SETUP=1       skip `notify setup`
#   NOTIFY_NO_CLI=1         skip linking notify into ~/.local/bin
set -euo pipefail

repo="mustafarslan/notify"
bundle_id="me.mustafarslan.notify"
fail() { echo "install.sh: $*" >&2; exit 1; }

[ "$(uname -s)" = Darwin ] || fail "Notify runs on macOS only."
major="$(sw_vers -productVersion | cut -d. -f1)"
[ "$major" -ge 15 ] || fail "Notify needs macOS 15 or later (this Mac has $(sw_vers -productVersion))."

if [ -n "${NOTIFY_VERSION:-}" ]; then
  base="https://github.com/$repo/releases/download/$NOTIFY_VERSION"
else
  base="https://github.com/$repo/releases/latest/download"
fi

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

echo "Downloading Notify ${NOTIFY_VERSION:-(latest)}…"
curl -fsSL -o "$tmp/Notify.zip" "$base/Notify.zip" || fail "download failed: $base/Notify.zip"
curl -fsSL -o "$tmp/Notify.zip.sha256" "$base/Notify.zip.sha256" || fail "download failed: $base/Notify.zip.sha256"
want="$(awk '{print $1}' "$tmp/Notify.zip.sha256")"
got="$(shasum -a 256 "$tmp/Notify.zip" | awk '{print $1}')"
[ -n "$want" ] && [ "$want" = "$got" ] || fail "checksum mismatch (expected $want, got $got): not installing."

ditto -x -k "$tmp/Notify.zip" "$tmp/unzipped"
[ -d "$tmp/unzipped/Notify.app" ] || fail "the download has no Notify.app."

if [ -n "${NOTIFY_APP_DIR:-}" ]; then
  dir="$NOTIFY_APP_DIR"
elif [ -w /Applications ]; then
  dir="/Applications"
else
  dir="$HOME/Applications"
fi
mkdir -p "$dir"
app="$dir/Notify.app"

# An update: the running agent quits first; the next `notify` command starts the new one.
if [ -d "$app" ]; then
  osascript -e "tell application id \"$bundle_id\" to quit" >/dev/null 2>&1 || true
  rm -rf "$app"
fi
ditto "$tmp/unzipped/Notify.app" "$app"
xattr -dr com.apple.quarantine "$app" 2>/dev/null || true
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$app" || true
echo "Installed $app ($(defaults read "$app/Contents/Info.plist" CFBundleShortVersionString))"

if [ -z "${NOTIFY_NO_CLI:-}" ]; then
  "$app/Contents/MacOS/notify" install-cli --user
  case ":$PATH:" in
    *":$HOME/.local/bin:"*) ;;
    *) echo "Add ~/.local/bin to your PATH to run notify, e.g.: echo 'export PATH=\"\$HOME/.local/bin:\$PATH\"' >> ~/.zshrc" ;;
  esac
fi

if [ -z "${NOTIFY_NO_SETUP:-}" ]; then
  echo "Opening Notify's setup: click Allow when macOS asks, and pick Alerts so questions stay on screen."
  "$app/Contents/MacOS/notify" setup || true
fi
echo "If banners show a grey icon instead of the bell: https://github.com/$repo#quick-start"
