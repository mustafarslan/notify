#!/usr/bin/env bash
# release.sh — the Developer ID build: signs Notify.app with your Developer ID Application
# certificate, the hardened runtime, the provisioning profile and the communication-notification
# entitlement; notarizes it with Apple and staples the ticket; zips it for download.
#
# Not yet tested with a real Developer ID. Fill in signing/release.env:
#   NOTIFY_SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)"
#   NOTIFY_PROFILE=/path/to/Notify_Developer_ID.provisionprofile   (capability: Communication Notifications)
#   NOTIFY_NOTARY_PROFILE=notify-notary    (xcrun notarytool store-credentials notify-notary …)
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
env_file="$root/signing/release.env"
[ -f "$env_file" ] || { echo "release.sh: create $env_file first (see the header of this script)"; exit 2; }
# shellcheck disable=SC1090
source "$env_file"
: "${NOTIFY_SIGN_IDENTITY:?}" "${NOTIFY_PROFILE:?}" "${NOTIFY_NOTARY_PROFILE:?}"

out="$root/dist/release"
"$root/scripts/build-app.sh" "$out"
app="$out/Notify.app"
version="$(defaults read "$app/Contents/Info.plist" CFBundleShortVersionString)"

cp "$NOTIFY_PROFILE" "$app/Contents/embedded.provisionprofile"
codesign --force --timestamp --options runtime -s "$NOTIFY_SIGN_IDENTITY" "$app/Contents/MacOS/notify"
codesign --force --timestamp --options runtime -s "$NOTIFY_SIGN_IDENTITY" \
  --entitlements "$root/signing/Notify.entitlements" "$app"
codesign --verify --strict --verbose=2 "$app"

zip="$out/Notify-$version.zip"
ditto -c -k --keepParent "$app" "$zip"
xcrun notarytool submit "$zip" --keychain-profile "$NOTIFY_NOTARY_PROFILE" --wait
xcrun stapler staple "$app"
rm -f "$zip" && ditto -c -k --keepParent "$app" "$zip"
spctl --assess --type execute --verbose "$app"
echo "released $zip"
