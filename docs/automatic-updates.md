# Automated signed updates

The workflow builds an Apple silicon candidate after app or resource changes land on `main`. It runs tests and validates the icon and app signature, then calculates the next patch and build number using the current appcast. Documentation-only edits and the workflow's own version commit do not start another release.

Publishing is disabled unless `SPECTRA_AUTO_PUBLISH` is set to `true`. Keep it disabled until a trusted maintainer has done the following:

1. Protect `main` and review changes to the workflow and signing scripts before merging. Do not make an environment secret available to pull requests or unrelated branches.
2. Create a `signed-updates` GitHub Actions environment and restrict deployments to the exact `main` branch.
3. Store the **existing** Spectra Sparkle EdDSA seed as the environment secret `SPARKLE_EDDSA_SEED`. The existing public key is embedded in installed apps. Do not rotate the key casually, paste it into a workflow, or include it in a candidate artifact. Securely retain the original in Keychain.
4. Run the workflow manually on `main` with publishing disabled and inspect the candidate. Enable publishing only after reviewing the results and confirming write access to `main` and `updates`.

The build job gets no signing key and cannot write branches. The publish job gets the key only during the signing step, checks it against the public key in the package, and removes its temporary copy. The later publication step does not receive the key. It uploads the versioned ZIP, compares the anonymous HTTPS bytes, then advances the appcast and source version together. Old ZIPs are kept. The updater remains opt-in on the user's Mac: people still approve each installation.

This is Sparkle signing, not Apple Developer ID or notarization. No Apple Developer account is required for this workflow.

If an asset push succeeds but the workflow cannot advance the feed, it leaves the prior feed intact. Check for a concurrent push or a branch protection block. The next run skips build numbers already in the updates tree. Do not replace a ZIP at an already-published URL.

- [GitHub environment controls](https://docs.github.com/en/actions/how-tos/deploy/configure-and-manage-deployments/manage-environments)
- [Sparkle update publishing](https://sparkle-project.org/documentation/publishing/)
