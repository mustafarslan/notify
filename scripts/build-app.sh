#!/usr/bin/env bash
# build-app.sh [out_dir] — builds Notify.app (release) with the notify command inside it:
#   <out_dir>/Notify.app/Contents/MacOS/NotifyAgent   the agent (posts notifications, gets clicks)
#   <out_dir>/Notify.app/Contents/MacOS/notify        the command (`notify install-cli` links it onto PATH)
# Signed ad-hoc (no Apple account). The GitHub release workflow ships this build; scripts/release.sh
# makes the Developer ID + notarized one from it.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
out="${1:-$root/dist}"
version="$(sed -n 's/^public let notifyVersion = "\(.*\)"/\1/p' "$root/Sources/NotifyCore/Model.swift")"
# The build number differs on every build: macOS caches an app's icon under it, so a rebuild with
# the same number keeps showing the old icon in notifications.
build="$(date -u +%Y%m%d%H%M)"
bundle_id="$(sed -n 's/^public let notifyBundleID = "\(.*\)"/\1/p' "$root/Sources/NotifyCore/Model.swift")"

# NOTIFY_UNIVERSAL=1: one app for Apple silicon and Intel (needs Xcode; the release workflow sets it).
archs=""
[ -n "${NOTIFY_UNIVERSAL:-}" ] && archs="--arch arm64 --arch x86_64"

cd "$root"
# shellcheck disable=SC2086
swift build -c release $archs --product NotifyAgent
# shellcheck disable=SC2086
swift build -c release $archs --product notify
# shellcheck disable=SC2086
bin="$(swift build -c release $archs --show-bin-path)"

app="$out/Notify.app"
rm -rf "$app" "$out/notify"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$bin/NotifyAgent" "$app/Contents/MacOS/NotifyAgent"
cp "$bin/notify" "$app/Contents/MacOS/notify"
[ -f "$root/assets/AppIcon.icns" ] && cp "$root/assets/AppIcon.icns" "$app/Contents/Resources/AppIcon.icns"

cat >"$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>$bundle_id</string>
  <key>CFBundleName</key><string>Notify</string>
  <key>CFBundleDisplayName</key><string>Notify</string>
  <key>CFBundleExecutable</key><string>NotifyAgent</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$version</string>
  <key>CFBundleVersion</key><string>$build</string>
  <key>LSMinimumSystemVersion</key><string>15.0</string>
  <key>LSUIElement</key><true/>
  <key>NSUserActivityTypes</key><array><string>INSendMessageIntent</string></array>
  <key>NSHumanReadableCopyright</key><string>© the author</string>
</dict>
</plist>
PLIST

# The compiled icon (Assets.car), which newer macOS prefers over AppIcon.icns. actool comes with
# Xcode, not with the Command Line Tools; without it the app keeps the .icns only, unless
# NOTIFY_REQUIRE_ICON=1 (the release workflow sets it). Before signing: the seal covers it.
if actool="$(xcrun --find actool 2>/dev/null)"; then
  work="$(mktemp -d)"
  trap 'rm -rf "$work"' EXIT
  set="$work/Assets.xcassets/AppIcon.appiconset"
  mkdir -p "$work/out" "$set"
  iconutil -c iconset "$root/assets/AppIcon.icns" -o "$work/AppIcon.iconset"
  cp "$work/AppIcon.iconset/"*.png "$set/"
  images=""
  for s in 16 32 128 256 512; do
    images="$images{\"idiom\":\"mac\",\"size\":\"${s}x${s}\",\"scale\":\"1x\",\"filename\":\"icon_${s}x${s}.png\"},"
    images="$images{\"idiom\":\"mac\",\"size\":\"${s}x${s}\",\"scale\":\"2x\",\"filename\":\"icon_${s}x${s}@2x.png\"},"
  done
  echo '{"info":{"author":"xcode","version":1}}' >"$work/Assets.xcassets/Contents.json"
  echo "{\"images\":[${images%,}],\"info\":{\"author\":\"xcode\",\"version\":1}}" >"$set/Contents.json"
  "$actool" "$work/Assets.xcassets" --compile "$work/out" --platform macosx \
    --minimum-deployment-target 15.0 --app-icon AppIcon \
    --output-partial-info-plist "$work/partial.plist" >"$work/actool.log" || { cat "$work/actool.log" >&2; exit 1; }
  cp "$work/out/Assets.car" "$app/Contents/Resources/Assets.car"
  plutil -replace CFBundleIconName -string AppIcon "$app/Contents/Info.plist"
elif [ -n "${NOTIFY_REQUIRE_ICON:-}" ]; then
  echo "no actool (needs Xcode): Assets.car can't be built" >&2; exit 1
else
  echo "no actool (needs Xcode): built without Assets.car" >&2
fi

# Inner binary first, then the bundle (which seals it).
codesign -s - --force --timestamp=none "$app/Contents/MacOS/notify"
codesign -s - --force --timestamp=none "$app"
echo "built $app ($version, $bundle_id, ad-hoc signed)"
