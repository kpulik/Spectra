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
VERSION="${SPECTRA_VERSION:-0.1.0}"
BUILD_NUMBER="${SPECTRA_BUILD_NUMBER:-1}"
SPARKLE_ARCHIVE="${SPECTRA_SPARKLE_ARCHIVE:-}"
FEED="${SPECTRA_UPDATE_FEED_URL:-}"
PUBLIC_KEY="${SPECTRA_UPDATE_PUBLIC_KEY:-}"
SPARKLE_SHA256="1a856d2a9edb8e628de88121d7be04cf0e2167f8641650b78fca00b14244cf27"

fail() { echo "error: $*" >&2; exit 1; }
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "Use a major.minor.patch version."
[[ "$BUILD_NUMBER" =~ ^[1-9][0-9]{0,8}$ ]] || fail "Use a positive integer build number."

SCRATCH=""
BUILD_ARGS=()
if [[ -n "$SPARKLE_ARCHIVE$FEED$PUBLIC_KEY" ]]; then
  [[ -f "$SPARKLE_ARCHIVE" ]] || fail "Set SPECTRA_SPARKLE_ARCHIVE to the official Sparkle 2.10.1 archive."
  [[ "$FEED" =~ ^https://[a-zA-Z0-9.-]+(/[a-zA-Z0-9._~/%-]+)+$ ]] || fail "Use an HTTPS feed URL without credentials, query parameters, or fragments."
  [[ "$PUBLIC_KEY" =~ ^[A-Za-z0-9+/]{43}=$ ]] || fail "Set the base64 Sparkle public key."
  [[ -n "${SPECTRA_BUILD_NUMBER:-}" ]] || fail "Set a monotonically increasing SPECTRA_BUILD_NUMBER for an update-enabled build."
  ACTUAL_SHA256="$(shasum -a 256 < "$SPARKLE_ARCHIVE")"
  [[ "${ACTUAL_SHA256%% *}" == "$SPARKLE_SHA256" ]] || fail "Sparkle archive checksum mismatch."
  SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/spectra-sparkle.XXXXXX")"
  trap 'rm -rf "$SCRATCH"' EXIT
  tar -xf "$SPARKLE_ARCHIVE" -C "$SCRATCH"
  [[ -d "$SCRATCH/Sparkle.framework" ]] || fail "Sparkle framework not found in pinned archive."
  BUILD_ARGS=(-Xswiftc -DSPECTRA_SPARKLE -Xswiftc -F -Xswiftc "$SCRATCH"
              -Xlinker -F -Xlinker "$SCRATCH" -Xlinker -rpath -Xlinker '@executable_path/../Frameworks')
fi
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
# Use separate SwiftPM roots to prevent a Sparkle binary from leaking into a source build.
if [[ -n "$SCRATCH" ]]; then
  BUILD_ARGS+=(--scratch-path .build/sparkle)
fi
swift build -c "$CONFIGURATION" --product "$APP_NAME" ${BUILD_ARGS[@]+"${BUILD_ARGS[@]}"}
BINARY="$(swift build -c "$CONFIGURATION" --product "$APP_NAME" ${BUILD_ARGS[@]+"${BUILD_ARGS[@]}"} --show-bin-path)/$APP_NAME"

echo "assembling $APP..."
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BINARY" "$APP/Contents/MacOS/$APP_NAME"
cp Resources/Spectra.icns "$APP/Contents/Resources/Spectra.icns"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key>                     <string>$APP_NAME</string>
    <key>CFBundleDisplayName</key>              <string>$APP_NAME</string>
    <key>CFBundleIconFile</key>                 <string>Spectra.icns</string>
    <key>CFBundleIdentifier</key>               <string>$BUNDLE_ID</string>
    <key>CFBundleExecutable</key>               <string>$APP_NAME</string>
    <key>CFBundlePackageType</key>              <string>APPL</string>
    <key>CFBundleShortVersionString</key>       <string>$VERSION</string>
    <key>CFBundleVersion</key>                  <string>$BUILD_NUMBER</string>
    <key>LSMinimumSystemVersion</key>           <string>$MIN_MACOS</string>
    <key>NSHighResolutionCapable</key>          <true/>
    <key>NSSupportsAutomaticTermination</key>   <false/>
    <key>NSSupportsSuddenTermination</key>      <false/>
    <key>NSHumanReadableCopyright</key>         <string>Spectra</string>
</dict>
</plist>
PLIST

if [[ -n "$SCRATCH" ]]; then
  mkdir -p "$APP/Contents/Frameworks"
  ditto "$SCRATCH/Sparkle.framework" "$APP/Contents/Frameworks/Sparkle.framework"
  cp "$SCRATCH/LICENSE" "$APP/Contents/Resources/Sparkle-LICENSE.txt"
  plist="$APP/Contents/Info.plist"
  plutil -insert SUFeedURL -string "$FEED" "$plist"
  plutil -insert SUPublicEDKey -string "$PUBLIC_KEY" "$plist"
  plutil -insert SURequireSignedFeed -bool YES "$plist"
  plutil -insert SUVerifyUpdateBeforeExtraction -bool YES "$plist"
  plutil -insert SUEnableAutomaticChecks -bool NO "$plist"
  plutil -insert SUAllowsAutomaticUpdates -bool NO "$plist"
fi

# This is a local/private build, not a Developer ID release.
codesign --force --sign - --timestamp=none "$APP"
codesign --verify --deep --strict "$APP"

echo "built $APP"
echo "run with: open $APP"
