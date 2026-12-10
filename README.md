# Spectra

Spectra is a Mac system monitor for figuring out what changed when your Mac slows down. Track performance in the dashboard, glance at it in the menu bar, or pin a floating overlay to your desktop.

![Spectra dashboard with example metrics, charts, and top processes](docs/images/dashboard.png)

## What you can do

- **Watch performance.** Track CPU, memory, GPU, disk, network, and energy in one place.
- **Investigate a slowdown.** Inspect the process tree, review the timeline, and compare saved snapshots to see what changed.
- **Manage processes.** Use Safe Mode to review an action before sending a signal to a process.
- **Ask about your metrics.** Use the optional assistant with Apple Intelligence or connect a provider of your choice.

## Build on your Mac

Use Xcode 26 or later. Spectra targets macOS 14 and later. The hosted updater currently supports Apple silicon Macs. The on-device assistant needs Apple Intelligence on macOS 26 or later.

From the project folder, review and run:

```bash
bash Scripts/build-with-updates.sh
```

The script shows the Sparkle download, the update feed, and the app path. Type `BUILD` to compile and locally sign the app. It does not launch Spectra or change macOS security settings. When it finishes, open `build/Spectra.app` in Finder.

For newer versions, choose **Check for Updates…** in the Spectra menu or under **Settings → General → Software Updates**. The app shows the proposed update and asks before installing it. You don't need to rebuild it yourself.

To build without an updater, run `bash Scripts/build-app.sh release` instead.

## Privacy

Monitoring stays on your Mac. If you use an external assistant, Spectra shows you what will be sent before you approve the request. Exports hide identifying details by default.

## License

[MIT](LICENSE). Sparkle is distributed with its own notices.
