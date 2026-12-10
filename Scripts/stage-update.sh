#!/bin/bash
# Prepare signed static update files. Never uploads or launches anything.
set -euo pipefail
fail() { printf 'error: %s\n' "$*" >&2; exit 1; }
[[ $# == 4 ]] || fail "Usage: stage-update.sh APP SPARKLE_ARCHIVE HTTPS_CHANNEL_DIRECTORY NEW_OUTPUT_DIRECTORY"
app="$1"; archive="$2"; base_url="$3"; output="$4"
[[ -f "$app/Contents/Info.plist" ]] || fail "App bundle not found."
[[ -f "$archive" ]] || fail "Use the official Sparkle 2.10.1 archive."
[[ "$base_url" =~ ^https://[a-zA-Z0-9.-]+(/[a-zA-Z0-9._~/%-]+)+$ ]] || fail "Use a stable HTTPS directory without a trailing slash, credentials, query, or fragment."
[[ ! -e "$output" ]] || fail "Output must be a new directory."
plist="$app/Contents/Info.plist"
value() { plutil -extract "$1" raw "$plist"; }
version="$(value CFBundleShortVersionString)"
number="$(value CFBundleVersion)"
min_os="$(value LSMinimumSystemVersion)"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ && "$number" =~ ^[1-9][0-9]{0,8}$ && "$min_os" =~ ^[0-9]+\.[0-9]+(\.[0-9]+)?$ ]] || fail "Invalid app version or minimum OS."
[[ "$(value CFBundleIdentifier)" == com.spectra.Spectra ]] || fail "Not the Spectra app."
[[ "$(value SUFeedURL)" == "$base_url/appcast.xml" ]] || fail "App feed URL and staged channel do not match."
[[ "$(value SURequireSignedFeed)" == true && "$(value SUVerifyUpdateBeforeExtraction)" == true ]] || fail "App must verify both feed and archive."
codesign --verify --deep --strict "$app"
# This channel currently publishes only Apple silicon packages.
[[ "$(lipo -archs "$app/Contents/MacOS/Spectra")" == arm64 ]] || fail "The current update channel requires an Apple silicon release build."
if [[ "$min_os" =~ ^[0-9]+\.[0-9]+$ ]]; then
  min_os="$min_os.0"
fi
digest="$(shasum -a 256 < "$archive")"
[[ "${digest%% *}" == 1a856d2a9edb8e628de88121d7be04cf0e2167f8641650b78fca00b14244cf27 ]] || fail "Sparkle archive checksum mismatch."
scratch="$(mktemp -d "${TMPDIR:-/tmp}/spectra-stage-tool.XXXXXX")"
trap 'rm -rf "$scratch"' EXIT
tar -xf "$archive" -C "$scratch"
if [[ -n "${SPECTRA_SIGNING_KEY_FILE:-}" ]]; then
  script_dir="$(cd "$(dirname "$0")" && pwd)"
  key="$(xcrun swift "$script_dir/sparkle-public-key.swift" "$SPECTRA_SIGNING_KEY_FILE")"
  key_options=(--ed-key-file "$SPECTRA_SIGNING_KEY_FILE")
else
  account=spectra-updates
  key="$("$scratch/bin/generate_keys" --account "$account" -p)"
  key_options=(--account "$account")
fi
[[ -n "$key" && "$key" == "$(value SUPublicEDKey)" ]] || fail "The project signing key does not match this app."
asset="Spectra-$version-$number.zip"
mkdir -p "$scratch/payload"
ditto -c -k --sequesterRsrc --keepParent "$app" "$scratch/payload/$asset"
length="$(stat -f %z "$scratch/payload/$asset")"
signature="$("$scratch/bin/sign_update" "${key_options[@]}" -p "$scratch/payload/$asset")"
[[ "$signature" =~ ^[A-Za-z0-9+/]{86}==$ ]] || fail "Unexpected update signature."
"$scratch/bin/sign_update" "${key_options[@]}" --verify "$scratch/payload/$asset" "$signature"
cat > "$scratch/payload/appcast.xml" <<XML
<?xml version="1.0" encoding="UTF-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>Spectra</title>
    <item>
      <title>Spectra $version</title>
      <sparkle:version>$number</sparkle:version>
      <sparkle:shortVersionString>$version</sparkle:shortVersionString>
      <sparkle:hardwareRequirements>arm64</sparkle:hardwareRequirements>
      <sparkle:minimumSystemVersion>$min_os</sparkle:minimumSystemVersion>
      <enclosure url="$base_url/$asset" length="$length" type="application/octet-stream" sparkle:edSignature="$signature" />
    </item>
  </channel>
</rss>
XML
"$scratch/bin/sign_update" "${key_options[@]}" "$scratch/payload/appcast.xml"
"$scratch/bin/sign_update" "${key_options[@]}" --verify "$scratch/payload/appcast.xml"
mkdir -- "$output"
mv -- "$scratch/payload/$asset" "$scratch/payload/appcast.xml" "$output/"
echo "Staged signed files locally. Confirm download of the archive before publishing the feed."
