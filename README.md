# Spectra

Investigate what changed on your Mac, from the first spike to the process behind it. Spectra is a native SwiftUI and AppKit system monitor with a full dashboard, a configurable menu bar, and a floating desktop overlay.

## What you can do

- **Spot a change.** Watch CPU, memory, GPU, disk, network, energy, and available sensors from the dashboard, menu bar, or click-through overlay.
- **Investigate it.** Filter or inspect the process tree, compare saved snapshots, and use the timeline and learned per-process baselines to see what was unusual. Correlation is not proof of cause.
- **Act deliberately.** Safe Mode explains destructive actions before confirmation. Spectra checks both the PID and the process start time again before sending a signal.
- **Ask for an explanation.** The optional read-only assistant uses Apple Intelligence when available. OpenAI, Anthropic, and compatible endpoints can be configured separately. For each external request, the app shows the endpoint and payload for review before sending. The assistant cannot control processes, change settings, use the shell, or read arbitrary files.

## Run from source

Use Xcode 26 or newer to compile against the Foundation Models SDK. The app targets macOS 14 or later; Apple Intelligence requires macOS 26 or later and an available on-device model. The build has been verified on Apple Silicon with Xcode 26.6; that is not a compatibility claim for every Mac or OS version.

```bash
./run.sh           # build and launch build/Spectra.app
./run.sh test      # Swift package tests
./run.sh selftest  # sample and check invariants on this Mac
```

The source build is ad-hoc signed where possible, not Developer ID signed or notarized. No distributable release is offered here.

## What the numbers mean

Restricted or unsupported values are labeled, not reported as zero. Some root-owned process data is unavailable to third-party apps, and GPU, sensor, and power coverage depends on hardware and macOS. Per-process network sampling is opt-in and runs macOS's `nettop` helper. Spectra's process energy score is its own heuristic, not Apple's Energy Impact. Estimated per-process watts are not direct process measurements.

## Data and privacy

Monitoring is local. External assistant requests are optional and contain the reviewed question and bounded telemetry. API keys are stored in macOS Keychain. Process exports preview what will be saved and redact identifying details by default.

## Screenshots

Images are cropped from the real SwiftUI/AppKit views using synthetic example data. No live telemetry is shown and no assistant request was sent.

<p>
  <img src="docs/images/process-inspector.png" alt="Process inspector with example CPU, memory, disk, network, and energy values" width="320">
  <img src="docs/images/assistant-review.png" alt="External assistant approval panel with an example endpoint and request body disclosure" width="360">
</p>

[Competitive priorities](docs/competitive-priorities.md)
