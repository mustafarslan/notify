#!/usr/bin/env bash
# make-icon.sh — renders assets/AppIcon.svg into assets/AppIcon.icns (scripts/build-app.sh picks it
# up). Needs rsvg-convert (`brew install librsvg`); iconutil ships with macOS. Run after editing the
# SVG and commit both files: builds don't need rsvg-convert.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
svg="$root/assets/AppIcon.svg"
command -v rsvg-convert >/dev/null || { echo "make-icon.sh: needs rsvg-convert (brew install librsvg)" >&2; exit 2; }
work="$(mktemp -d)"; trap 'rm -rf "$work"' EXIT
set_dir="$work/AppIcon.iconset"; mkdir -p "$set_dir"
for s in 16 32 128 256 512; do
    rsvg-convert -w "$s" -h "$s" "$svg" -o "$set_dir/icon_${s}x${s}.png"
    rsvg-convert -w $((s * 2)) -h $((s * 2)) "$svg" -o "$set_dir/icon_${s}x${s}@2x.png"
done
iconutil -c icns "$set_dir" -o "$root/assets/AppIcon.icns"
echo "wrote assets/AppIcon.icns"
