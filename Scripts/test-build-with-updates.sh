#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
p="$(mktemp -d "${TMPDIR:-/tmp}/spectra-bootstrap-test.XXXXXX")"
trap 'rm -rf "$p"' EXIT
key=AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=
valid_url=https://example.invalid/appcast.xml
printf '%s\n' "$valid_url" "$key" 0.1.1 2 > "$p/valid"

reject() {
  local file="$1" reason="$2"
  if bash Scripts/build-with-updates.sh "$file" </dev/null > "$p/result" 2>&1; then
    echo "Unexpected acceptance: $reason" >&2; return 1
  fi
  grep -Fq "$reason" "$p/result" || { cat "$p/result" >&2; return 1; }
  echo "PASS: $reason"
}
reject "$p/missing" 'No update channel is configured'
printf '%s\n' 'http://example.invalid/appcast.xml' "$key" 0.1.1 2 > "$p/bad"
reject "$p/bad" 'Expected an HTTPS feed URL'
printf '%s\n' "$valid_url" "$key" 0.1.1 2 bogus > "$p/bad"
reject "$p/bad" 'exactly four configuration lines'
cp "$p/valid" "$p/bad"
printf bogus >> "$p/bad"
reject "$p/bad" 'exactly four configuration lines'
reject "$p/valid" 'confirm the build interactively'
grep -Fq 'build/Spectra.app' "$p/result"
grep -Fq "$valid_url" "$p/result"
