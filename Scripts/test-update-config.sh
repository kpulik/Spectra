#!/bin/bash
# No downloads, Swift builds, or user data required for these rejection tests.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp="$(mktemp -d "${TMPDIR:-/tmp}/spectra-config-test.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT
printf 'not a Sparkle archive\n' > "$tmp/fake.tar.xz"
public_key='AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA='
valid_url='https://example.invalid/appcast.xml'

expect_failure() {
  local expected="$1"
  shift
  if env -i PATH="$PATH" "$@" bash Scripts/build-app.sh debug > "$tmp/result" 2>&1; then
    echo "Unexpectedly accepted invalid input: $expected" >&2
    exit 1
  fi
  if ! grep -Fq "$expected" "$tmp/result"; then
    cat "$tmp/result" >&2
    exit 1
  fi
  printf 'PASS: %s\n' "$expected"
}
expect_failure 'major.minor.patch' SPECTRA_VERSION=1
expect_failure 'positive integer build number' SPECTRA_BUILD_NUMBER=01
expect_failure 'official Sparkle 2.10.1 archive' SPECTRA_UPDATE_FEED_URL="$valid_url"
expect_failure 'Use an HTTPS feed URL' SPECTRA_SPARKLE_ARCHIVE="$tmp/fake.tar.xz" SPECTRA_UPDATE_FEED_URL='http://example.invalid/appcast.xml'
expect_failure 'Use an HTTPS feed URL' SPECTRA_SPARKLE_ARCHIVE="$tmp/fake.tar.xz" SPECTRA_UPDATE_FEED_URL='https://example.invalid/appcast.xml?token=fake'
expect_failure 'Set the base64 Sparkle public key' SPECTRA_SPARKLE_ARCHIVE="$tmp/fake.tar.xz" SPECTRA_UPDATE_FEED_URL="$valid_url" SPECTRA_UPDATE_PUBLIC_KEY=bad
expect_failure 'increasing SPECTRA_BUILD_NUMBER' SPECTRA_SPARKLE_ARCHIVE="$tmp/fake.tar.xz" SPECTRA_UPDATE_FEED_URL="$valid_url" SPECTRA_UPDATE_PUBLIC_KEY="$public_key"
expect_failure 'archive checksum mismatch' SPECTRA_SPARKLE_ARCHIVE="$tmp/fake.tar.xz" SPECTRA_UPDATE_FEED_URL="$valid_url" SPECTRA_UPDATE_PUBLIC_KEY="$public_key" SPECTRA_BUILD_NUMBER=2
