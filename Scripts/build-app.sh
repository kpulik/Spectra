#!/bin/bash
# Builds Spectra.app.
#
# SwiftPM produces a bare executable; a menu bar item, an NSPanel overlay and a normal
# activation policy all need a real bundle, so this assembles one around it.
#
# DEVELOPER_DIR points at Xcode because xcode-select here targets the Command Line Tools,
# which ship neither the SwiftUI macro plugins nor XCTest.
set -euo pipefail
cd "$(dirname "$0")/.."

CONFIGURATION="${1:-release}"
APP_NAME="Spectra"
BUNDLE_ID="com.spectra.Spectra"
VERSION="0.1.0"
MIN_MACOS="14.0"
OUT_DIR="build"
APP="$OUT_DIR/$APP_NAME.app"

if [ -z "${DEVELOPER_DIR:-}" ]; then
  for candidate in /Applications/Xcode.app /Applications/Xcode-beta.app; do
    if [ -d "$candidate/Contents/Developer" ]; then
      export DEVELOPER_DIR="$candidate/Contents/Developer"
      break
    fi
  done
fi
if [ -z "${DEVELOPER_DIR:-}" ]; then
  echo "error: Xcode is required to build the app (SwiftUI macro plugins live there)." >&2
  echo "       The Command Line Tools alone cannot compile the SwiftUI layer." >&2
  exit 1
fi
echo "using DEVELOPER_DIR=$DEVELOPER_DIR"

echo "building ($CONFIGURATION)..."
swift build -c "$CONFIGURATION" --product "$APP_NAME"
BINARY="$(swift build -c "$CONFIGURATION" --product "$APP_NAME" --show-bin-path)/$APP_NAME"

echo "assembling $APP..."
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BINARY" "$APP/Contents/MacOS/$APP_NAME"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key>                     <string>$APP_NAME</string>
    <key>CFBundleDisplayName</key>              <string>$APP_NAME</string>
    <key>CFBundleIdentifier</key>               <string>$BUNDLE_ID</string>
    <key>CFBundleExecutable</key>               <string>$APP_NAME</string>
    <key>CFBundlePackageType</key>              <string>APPL</string>
    <key>CFBundleShortVersionString</key>       <string>$VERSION</string>
    <key>CFBundleVersion</key>                  <string>$VERSION</string>
    <key>LSMinimumSystemVersion</key>           <string>$MIN_MACOS</string>
    <key>NSHighResolutionCapable</key>          <true/>
    <key>NSSupportsAutomaticTermination</key>   <false/>
    <key>NSSupportsSuddenTermination</key>      <false/>
    <key>NSHumanReadableCopyright</key>         <string>Spectra</string>
</dict>
</plist>
PLIST

# Ad-hoc signature. There is no Apple Developer certificate on this machine, so the app is
# unsigned in the distributable sense; this is only enough for macOS to launch it locally.
codesign --force --sign - --timestamp=none "$APP" >/dev/null 2>&1 || {
  echo "warning: ad-hoc codesign failed; the app may not launch" >&2
}

echo "built $APP"
echo "run with: open $APP"
