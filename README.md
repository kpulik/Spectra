# Spectra

Spectra is a Mac system monitor for figuring out what changed when your Mac slows down. Track performance in the dashboard, glance at it in the menu bar, or pin a floating overlay to your desktop.

![Spectra dashboard with example metrics, charts, and top processes](docs/images/dashboard.png)

## What you can do

- **Watch performance.** Track CPU, memory, GPU, disk, network, and energy in one place.
- **Investigate a slowdown.** Inspect the process tree, review the timeline, and compare saved snapshots to see what changed.
- **Manage processes.** Use Safe Mode to review an action before sending a signal to a process.
- **Ask about your metrics.** Use the optional assistant with Apple Intelligence or connect a provider of your choice.

## Run from source

Build with Xcode 26 or later. Spectra targets macOS 14 and later. The on-device assistant requires Apple Intelligence on macOS 26 or later.

```bash
./run.sh
```

The script builds and opens Spectra.

## Privacy

Monitoring stays on your Mac. If you use an external assistant, Spectra shows you what will be sent before you approve the request. Exports hide identifying details by default.
