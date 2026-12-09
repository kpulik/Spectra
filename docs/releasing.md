# Packaging Spectra updates

A normal source build has no updater dependency. To enable manual update checks, build on macOS with Xcode and set all of the following:

| Environment variable | Value |
| --- | --- |
| `SPECTRA_SPARKLE_ARCHIVE` | Path to `Sparkle-2.10.1.tar.xz` from the [official Sparkle release](https://github.com/sparkle-project/Sparkle/releases/tag/2.10.1). The build verifies its pinned SHA-256 before extraction. |
| `SPECTRA_UPDATE_FEED_URL` | Stable HTTPS URL to the signed Sparkle appcast, without credentials, a query string, or a fragment. |
| `SPECTRA_UPDATE_PUBLIC_KEY` | Base64 Sparkle Ed25519 **public** key. Keep the matching private key off the repo and out of the app. |
| `SPECTRA_VERSION` | Display version, such as `0.1.1`. |
| `SPECTRA_BUILD_NUMBER` | Positive integer greater than the last shipped build number. |

Run `./Scripts/build-app.sh release`. The resulting app is **ad hoc signed for private testing**, not Developer ID signed or notarized. The update menu requires user confirmation. Automatic checks and automatic installation are off.

## Release checks

1. Run `bash Scripts/test-update-config.sh`. Build both with and without updater settings.
2. Build and test two increasing versions with the same app identifier, public key, and feed. Verify clean launch, download, install, relaunch, preferences, and tamper rejection.
3. Zip the finished bundle with `ditto -c -k --sequesterRsrc --keepParent`. Sign and verify both the final archive and the appcast according to [Sparkle's release instructions](https://sparkle-project.org/documentation/publishing/).
4. Verify that the app can reach the feed and download the exact archive as the intended recipient before publishing the appcast. Private GitHub Releases are not usable as anonymous download URLs. Never embed a GitHub token or private signing key.
5. Before public distribution, add Developer ID signing and Apple notarization and verify Gatekeeper on a clean Mac.
