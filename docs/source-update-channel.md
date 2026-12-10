# Source builds with in-app updates

A source build can include Sparkle so users build once and install subsequent updates in-app. The initial build is run by the user, with an interactive preview. The app does not run a build script when updating.

## Channel setup

After choosing a stable HTTPS location for the update files, generate a dedicated Sparkle key on the signing Mac using the official Sparkle 2.10.1 `generate_keys --account spectra-updates` tool. Keep the private key in Keychain. Set the source checkout's `update-channel.conf` to exactly four lines:

1. HTTPS URL ending in `/appcast.xml`.
2. Public Ed25519 key printed by Sparkle.
3. Display version of the source snapshot (for example, `0.1.1`).
4. Build number of that same snapshot (for example, `1`).

Publish a channel configuration only after the real channel and strict end-to-end update tests pass. Without it, the normal source-build command still works. Do not point a stable channel at private URLs or package a token in the app.

## User flow

Review `Scripts/build-with-updates.sh` and run it from the checkout with Bash. It previews the pinned Sparkle download URL, build command, version, output path, and update feed. Only typing `BUILD` starts the work. It verifies the archive against the pinned checksum, uses the standard local build, and leaves launch to the user. For an update, use **Check for Updates…**, review the offered version, and approve installation and relaunch.

## Produce updates

Compile a newer build from its exact source snapshot. Use the same channel and key but a strictly higher build number. To produce the ZIP and signed feed locally, use:

```bash
bash Scripts/stage-update.sh /path/to/Spectra.app /path/to/Sparkle-2.10.1.tar.xz \
  https://example.invalid/updates ./staging-directory
```

This uses the `spectra-updates` Keychain identity, verifies the ZIP and feed, and does not upload or launch anything. Host the versioned ZIP before publishing the feed that references it. The app needs static HTTPS files, not a GitHub Release entry. If you're distributing an Apple-notarized build, do that before creating and signing the ZIP.

[Building and signing releases](releasing.md)
