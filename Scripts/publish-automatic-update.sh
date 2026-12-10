#!/bin/bash
# Invoked on a GitHub-hosted publish runner, not by the application.
set -euo pipefail
test "$#" = 2
: "${GITHUB_SHA:?Expected source commit}" "${GH_TOKEN:?Expected the workflow token}"
candidate="$(cd "$1" && pwd)"
signed="$(cd "$2" && pwd)"
source_root="$(cd "$(dirname "$0")/.." && pwd)"
remote=https://github.com/kpulik/Spectra.git
raw=https://raw.githubusercontent.com/kpulik/Spectra/refs/heads/updates
base="$(cat "$candidate/updates-base")"
source="$(cat "$candidate/source-sha")"
[[ "$base" =~ ^[a-f0-9]{40}$ && "$source" =~ ^[a-f0-9]{40}$ ]]
test "$source" = "$GITHUB_SHA"
version="$(sed -n '3p' "$candidate/channel.conf")"
number="$(sed -n '4p' "$candidate/channel.conf")"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ && "$number" =~ ^[1-9][0-9]{0,8}$ ]]
asset="Spectra-$version-$number.zip"
test -s "$signed/$asset" && test -s "$signed/appcast.xml"
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT

ga() { git -c credential.helper= -c 'credential.https://github.com.helper=!gh auth git-credential' "$@"; }
head_at() { ga ls-remote "$remote" "refs/heads/$1" | cut -f1; }
author() { git -c user.name='github-actions[bot]' -c user.email='41898282+github-actions[bot]@users.noreply.github.com' "$@"; }
fetch_public() {
  curl -q -fLsS --proto '=https' --proto-redir '=https' --retry 5 --retry-all-errors --retry-delay 2 --max-time 20 "$1" -o "$2"
}
test "$(head_at main)" = "$source"
test "$(head_at updates)" = "$base"
fetch_public "https://raw.githubusercontent.com/kpulik/Spectra/$base/appcast.xml" "$scratch/previous.xml"
ga clone -q --branch updates --single-branch "$remote" "$scratch/channel"
cd "$scratch/channel"
test "$(git rev-parse HEAD)" = "$base"
git ls-tree --name-only "$base" > "$scratch/reserved.txt"
python3 "$source_root/Scripts/prepare-automatic-update.py" "$source_root/update-channel.conf" \
  "$scratch/previous.xml" "$scratch/reserved.txt" > "$scratch/expected.conf"
cmp "$scratch/expected.conf" "$candidate/channel.conf"
test ! -e "$asset"
cp "$signed/$asset" .
git add "$asset"
author commit -qm "Stage signed Spectra $version updater package"
asset_commit="$(git rev-parse HEAD)"
ga push "$remote" HEAD:refs/heads/updates
fetch_public "$raw/$asset" "$scratch/download.zip"
cmp "$scratch/download.zip" "$signed/$asset"
cp "$signed/appcast.xml" .
git add appcast.xml
author commit -qm "Offer Spectra $version in the app"
feed_commit="$(git rev-parse HEAD)"

ga fetch "$remote" refs/heads/main:refs/remotes/production/main
test "$(git rev-parse refs/remotes/production/main)" = "$source"
git switch -qc release-source "$source"
cp "$candidate/channel.conf" update-channel.conf
git add update-channel.conf
author commit -qm "Set Spectra source builds to $version"
test "$(head_at main)" = "$source"
test "$(head_at updates)" = "$asset_commit"
ga push --atomic "$remote" "${feed_commit}:refs/heads/updates" HEAD:refs/heads/main
fetch_public "https://raw.githubusercontent.com/kpulik/Spectra/$feed_commit/appcast.xml" "$scratch/published.xml"
cmp "$scratch/published.xml" "$signed/appcast.xml"
printf 'Verified Spectra %s (build %s) on the public update branch.\n' "$version" "$number"
