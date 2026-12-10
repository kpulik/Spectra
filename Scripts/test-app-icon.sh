#!/bin/bash
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
app="${1:-$root/build/Spectra.app}"
plist="$app/Contents/Info.plist"
test -f "$plist"
icon="$(plutil -extract CFBundleIconFile raw "$plist" 2>/dev/null)" || {
  echo 'FAIL: CFBundleIconFile is missing from Info.plist.' >&2
  exit 1
}
test "$icon" = "Spectra.icns"
cmp "$root/Resources/Spectra.icns" "$app/Contents/Resources/$icon"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/spectra-icon-check.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT
iconutil -c iconset -o "$tmp/Spectra.iconset" "$app/Contents/Resources/$icon"
for spec in icon_16x16.png:16 icon_32x32@2x.png:64 icon_512x512@2x.png:1024; do
  name="${spec%:*}"
  pixels="${spec#*:}"
  size="$(sips -g pixelWidth -g pixelHeight "$tmp/Spectra.iconset/$name")"
  grep -Eq "^[[:space:]]*pixelWidth: ${pixels}$" <<< "$size"
  grep -Eq "^[[:space:]]*pixelHeight: ${pixels}$" <<< "$size"
done
echo 'PASS: Spectra icon is registered and packaged at Dock and Retina sizes.'
