#!/bin/bash
# Build a local copy with the app's signed update channel enabled.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { printf 'error: %s\n' "$*" >&2; exit 1; }

if [[ ${1:-} == --help ]]; then
  printf 'Usage: bash Scripts/build-with-updates.sh [channel-file]\n'
  exit 0
fi
[[ $# -le 1 ]] || fail "Supply at most one channel file."
CHANNEL="${1:-$ROOT/update-channel.conf}"
[[ -r "$CHANNEL" ]] || fail "No update channel is configured. Use the plain source build."
{
  IFS= read -r FEED && IFS= read -r KEY && IFS= read -r VERSION && IFS= read -r NUMBER \
    || fail "Expected four configuration lines ending in a newline."
  EXTRA=""
  if IFS= read -r EXTRA || [[ -n "$EXTRA" ]]; then
    fail "Expected exactly four configuration lines."
  fi
} < "$CHANNEL"
[[ "$FEED" =~ ^https://[a-zA-Z0-9.-]+(/[a-zA-Z0-9._~/%-]+)+$ ]] || fail "Expected an HTTPS feed URL with no credentials, query, or fragment."
[[ "$KEY" =~ ^[A-Za-z0-9+/]{43}=$ ]] || fail "Expected a base64 update public key."
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "Expected a major.minor.patch version."
[[ "$NUMBER" =~ ^[1-9][0-9]{0,8}$ ]] || fail "Expected a positive build number."

ARCHIVE_URL=https://github.com/sparkle-project/Sparkle/releases/download/2.10.1/Sparkle-2.10.1.tar.xz
cat <<PLAN
Spectra $VERSION (build $NUMBER), built on this Mac.
Download: $ARCHIVE_URL
Build: bash Scripts/build-app.sh release (SwiftPM, then local code signing)
Output: build/Spectra.app (replaces a previous build in this checkout)
Update checks: $FEED
No administrator access, security-settings changes, or automatic launch.
PLAN
if [[ ! -t 0 ]]; then fail "Open a terminal and confirm the build interactively."; fi
printf '\nType BUILD to download and build, or press Return to cancel: '
if ! IFS= read -r answer || [[ "$answer" != BUILD ]]; then
  printf 'Canceled. Nothing downloaded or built.\n'
  exit 0
fi
scratch="$(mktemp -d "${TMPDIR:-/tmp}/spectra-bootstrap.XXXXXX")"
trap 'rm -rf "$scratch"' EXIT
curl -fLsS --proto '=https' --proto-redir '=https' --max-time 120 "$ARCHIVE_URL" -o "$scratch/Sparkle.tar.xz"
cd "$ROOT"
SPECTRA_SPARKLE_ARCHIVE="$scratch/Sparkle.tar.xz" \
SPECTRA_UPDATE_FEED_URL="$FEED" SPECTRA_UPDATE_PUBLIC_KEY="$KEY" \
SPECTRA_VERSION="$VERSION" SPECTRA_BUILD_NUMBER="$NUMBER" \
  bash Scripts/build-app.sh release
