import AppKit
import Darwin
import SwiftUI
import SpectraCore

/// Fast, non-destructive rendering coverage for the app's critical interaction surfaces.
///
/// This is intentionally in-process. Swift Package Manager cannot define an XCUITest host
/// application, while an Accessibility script would require users and CI to grant control
/// of the Mac. Each case still constructs and lays out the real SwiftUI/AppKit surface.
@MainActor
enum UISmokeTest {
    static func run(verbose: Bool = true) -> Bool {
        _ = NSApplication.shared
        var failures: [String] = []
        let store = PreferencesStore(initialValues: Preferences(), persistChanges: false)
        let subscription = ChatGPTSubscription(load: { nil }, save: { _ in }, requestData: { _ in
            throw ChatGPTAuthError.disconnected
        })
        let model = AppModel(preferences: store, chatGPTSubscription: subscription)

        // Measure each destination's own content, not RootView. A NavigationSplitView reports
        // the container's size for whatever it wraps, so measuring through RootView passes even
        // when the page renders nothing.
        for destination in SidebarItem.allCases {
            model.navigation.sidebarSelection = destination
            verifyRendering(
                "navigation.\(destination.rawValue)",
                DetailContentView(destination: destination).environment(model),
                frame: CGSize(width: 1180, height: 760),
                failures: &failures,
                verbose: verbose
            )
        }
        model.navigation.sidebarSelection = .overview
        verifyRendering(
            "ChatGPT subscription configuration",
            Form { ChatGPTSubscriptionSettingsView() }.formStyle(.grouped).environment(model),
            frame: CGSize(width: 560, height: 430),
            failures: &failures,
            verbose: verbose
        )
        verifyRendering(
            "root shell",
            RootView().environment(model),
            frame: CGSize(width: 1180, height: 760),
            failures: &failures,
            verbose: verbose
        )

        // Dark mode: a fitting size is identical in both appearances, so measuring layout
        // would assert nothing about it. Rasterise each destination in both appearances
        // instead and require the pixels to differ, which is what actually fails when a
        // surface hardcodes a colour rather than adapting.
        for destination in SidebarItem.allCases {
            verifyAppearanceAdaptation(
                "appearance.\(destination.rawValue)",
                DetailContentView(destination: destination).environment(model),
                frame: CGSize(width: 900, height: 620),
                failures: &failures,
                verbose: verbose
            )
        }

        let process = fixtureProcess()
        model.navigation.inspect(process.identity)
        if model.navigation.sidebarSelection != .processes
            || model.navigation.requestedProcessIdentity != process.identity {
            failures.append("process inspection did not route by stable identity")
        } else if verbose {
            print("PASS: process inspection routes by stable identity")
        }
        verifyRendering(
            "process inspector",
            ProcessDetailView(process: process, requestAction: { _ in }, close: {})
                .environment(model),
            frame: CGSize(width: 420, height: 700),
            failures: &failures,
            verbose: verbose
        )
        verifyRendering(
            "termination confirmation",
            TerminationConfirmationView(
                action: PendingAction(process: process, signal: .kill),
                completion: { _ in }
            )
            .environment(model),
            frame: CGSize(width: 440, height: 600),
            failures: &failures,
            verbose: verbose
        )

        do {
            let settings = AssistantSettings(
                provider: .openAICompatible,
                model: "smoke-model",
                baseURL: "https://example.invalid/v1"
            )
            let context = AssistantContextSnapshot(
                text: "state=LIVE\ncpu_total=42%",
                relatedProcesses: [AssistantProcessReference(
                    identity: process.identity,
                    name: process.name,
                    pid: process.pid
                )]
            )
            let request = try AssistantRemoteClient.request(
                settings: settings,
                apiKey: "not-a-real-key",
                question: "Explain CPU load",
                context: context.text
            )
            let preview = AssistantRequestPreview(
                settings: settings,
                request: request,
                question: "Explain CPU load",
                context: context,
                destination: .cpu
            )
            verifyRendering(
                "AI request review",
                AssistantDataReview(preview: preview, confirm: {}, cancel: {}),
                frame: CGSize(width: 420, height: 640),
                failures: &failures,
                verbose: verbose
            )
        } catch {
            failures.append("AI request review could not be prepared: \(error)")
        }

        let exported = Exporter.processes(
            ProcessSnapshotSet(
                timestamp: Date(),
                processes: [process],
                restrictedCount: 0,
                collectionDuration: 0.001
            ),
            format: .csv,
            privacy: .redacted
        )
        verifyRendering(
            "export review",
            ExportReviewView(
                preview: ExportPreview(name: "spectra-processes.csv", contents: exported),
                cancel: {},
                save: {}
            ),
            frame: CGSize(width: 600, height: 450),
            failures: &failures,
            verbose: verbose
        )

        for tab in [SettingsTab.appearance, .overlay] {
            model.navigation.settingsSelection = tab
            verifyRendering(
                tab == .appearance ? "menu-bar configuration" : "overlay configuration",
                PreferencesView().environment(model),
                frame: CGSize(width: 760, height: 720),
                failures: &failures,
                verbose: verbose
            )
        }

        let overlayController = OverlayController(model: model)
        model.preferences.values.overlayLayout = .compact
        let compact = renderedSize(
            OverlayView().environment(model).environment(overlayController),
            frame: CGSize(width: 640, height: 900)
        )
        model.preferences.values.overlayLayout = .expanded
        let expanded = renderedSize(
            OverlayView().environment(model).environment(overlayController),
            frame: CGSize(width: 640, height: 900)
        )
        if isValid(compact), isValid(expanded), expanded.height > compact.height {
            if verbose {
                print("PASS: overlay compact and expanded layouts report distinct fitting sizes")
            }
        } else {
            failures.append(
                "overlay sizing invalid: compact \(compact.width)x\(compact.height), expanded \(expanded.width)x\(expanded.height)"
            )
        }

        let resized = OverlayGeometry.resizedFrame(
            from: CGRect(x: 20, y: 300, width: 260, height: 130),
            translation: CGSize(width: 80, height: 50),
            minimum: CGSize(width: 150, height: 44),
            maximum: CGSize(width: 640, height: 900)
        )
        if resized.size == CGSize(width: 340, height: 180) {
            if verbose { print("PASS: overlay resize handle geometry") }
        } else {
            failures.append("overlay resize handle geometry produced \(resized.size)")
        }

        model.stop()
        if failures.isEmpty {
            if verbose { print("PASS: all UI smoke scenarios") }
            return true
        }
        if verbose {
            for failure in failures { print("FAIL: \(failure)") }
        }
        return false
    }

    private static func verifyRendering<Content: View>(
        _ name: String,
        _ view: Content,
        frame: CGSize,
        failures: inout [String],
        verbose: Bool
    ) {
        let size = renderedSize(view, frame: frame)
        if isValid(size) {
            if verbose { print("PASS: \(name) rendered") }
        } else {
            failures.append("\(name) returned invalid fitting size \(size.width)x\(size.height)")
        }
    }

    private static func renderedSize<Content: View>(_ view: Content, frame: CGSize) -> CGSize {
        let hosting = NSHostingView(rootView: AnyView(view))
        hosting.frame = CGRect(origin: .zero, size: frame)
        let window = NSWindow(
            contentRect: hosting.frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        // NSWindow.isReleasedWhenClosed defaults to true, so close() below releases a window
        // that ARC also releases at scope exit. The double release only faults once something
        // drains the pool afterwards, which is why this passed standalone and crashed under
        // XCTest's memory checker.
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        window.layoutIfNeeded()
        hosting.layoutSubtreeIfNeeded()
        let fittingSize = hosting.fittingSize
        let result = isValid(fittingSize)
            ? fittingSize
            : (hosting.subviews.isEmpty ? .zero : hosting.bounds.size)
        window.contentView = nil
        window.close()
        return result
    }

    private static func verifyAppearanceAdaptation<Content: View>(
        _ name: String,
        _ view: Content,
        frame: CGSize,
        failures: inout [String],
        verbose: Bool
    ) {
        guard let light = drawnContent(view, frame: frame, appearance: .aqua) else {
            failures.append("\(name) could not be rasterised in light appearance")
            return
        }
        guard let dark = drawnContent(view, frame: frame, appearance: .darkAqua) else {
            failures.append("\(name) could not be rasterised in dark appearance")
            return
        }
        guard light.coverage > 0.001, dark.coverage > 0.001 else {
            failures.append(
                "\(name) drew nothing to compare: light coverage \(String(format: "%.4f", light.coverage)), dark \(String(format: "%.4f", dark.coverage))"
            )
            return
        }
        // Direction is not fixed. A surface that paints its own background is bright in light
        // and dark in dark, while one that leaves the background to the window contributes
        // only glyphs, which run black in light and white in dark. Either way the drawn
        // pixels invert; a surface that hardcodes its colours barely moves.
        let shift = abs(light.luminance - dark.luminance)
        guard shift > 0.25 else {
            failures.append(
                "\(name) did not adapt to dark appearance: drawn luminance \(String(format: "%.3f", light.luminance)) light vs \(String(format: "%.3f", dark.luminance)) dark"
            )
            return
        }
        if verbose { print("PASS: \(name) adapts to dark appearance") }
    }

    /// Luminance of the pixels the surface actually draws, plus how much of the frame it
    /// covers. Transparent pixels are excluded: most surfaces leave the background to the
    /// window, so averaging them in would swamp the signal with empty space.
    private static func drawnContent<Content: View>(
        _ view: Content,
        frame: CGSize,
        appearance: NSAppearance.Name
    ) -> (luminance: Double, coverage: Double)? {
        let hosting = NSHostingView(rootView: AnyView(view))
        hosting.frame = CGRect(origin: .zero, size: frame)
        hosting.appearance = NSAppearance(named: appearance)
        let window = NSWindow(
            contentRect: hosting.frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: appearance)
        window.contentView = hosting
        window.layoutIfNeeded()
        hosting.layoutSubtreeIfNeeded()
        defer {
            window.contentView = nil
            window.close()
        }
        guard let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else {
            return nil
        }
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        var drawnTotal = 0.0
        var drawn = 0
        var sampled = 0
        let step = 8
        var y = 0
        while y < rep.pixelsHigh {
            var x = 0
            while x < rep.pixelsWide {
                sampled += 1
                if let colour = rep.colorAt(x: x, y: y), colour.alphaComponent > 0.05 {
                    drawnTotal += 0.2126 * Double(colour.redComponent)
                        + 0.7152 * Double(colour.greenComponent)
                        + 0.0722 * Double(colour.blueComponent)
                    drawn += 1
                }
                x += step
            }
            y += step
        }
        guard sampled > 0 else { return nil }
        let coverage = Double(drawn) / Double(sampled)
        return (drawn > 0 ? drawnTotal / Double(drawn) : 0, coverage)
    }

    private static func isValid(_ size: CGSize) -> Bool {
        size.width.isFinite && size.height.isFinite && size.width > 1 && size.height > 1
    }

    private static func fixtureProcess() -> ProcessSnapshot {
        ProcessSnapshot(
            identity: ProcessIdentity(
                pid: getpid(),
                startTimeMicroseconds: UInt64(Date().timeIntervalSince1970 * 1_000_000)
            ),
            name: "Spectra UI Smoke Fixture",
            shortName: "SpectraFixture",
            executablePath: "/Applications/Spectra.app/Contents/MacOS/Spectra",
            bundleIdentifier: "com.spectra.Spectra",
            applicationName: "Spectra",
            parentPID: getppid(),
            uid: getuid(),
            userName: "local-user",
            state: .running,
            isApplication: true,
            is64Bit: true,
            architecture: "arm64",
            cpuPercent: .available(4.2),
            cpuTimeSeconds: .available(12.5),
            memoryFootprint: .available(96 * 1_024 * 1_024),
            residentSize: .available(88 * 1_024 * 1_024),
            virtualSize: .available(2 * 1_024 * 1_024 * 1_024),
            threadCount: .available(9),
            diskBytesRead: .available(1_024),
            diskBytesWritten: .available(2_048),
            diskReadRate: .available(512),
            diskWriteRate: .available(256),
            idleWakeupsPerSecond: .available(0.4),
            contextSwitchesPerSecond: .available(3.2),
            attribution: ProcessAttribution(
                gpuPercent: .available(1.2),
                networkInRate: .available(128),
                networkOutRate: .available(64),
                energy: .available(ProcessEnergy(score: 4.8, estimatedWatts: nil))
            )
        )
    }
}
