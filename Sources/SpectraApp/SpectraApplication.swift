import AppKit
import Darwin
import SwiftUI
import SpectraCore
#if SPECTRA_SPARKLE
import Sparkle
#endif

struct SpectraApplication: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model: AppModel

    init() {
        let benchmark = CommandLine.arguments.contains("--benchmark-background")
        let preferences: PreferencesStore
        if benchmark {
            var values = Preferences()
            values.isGlobalOverlayShortcutEnabled = false
            preferences = PreferencesStore(initialValues: values, persistChanges: false)
        } else {
            preferences = PreferencesStore()
        }
        let model = AppModel(preferences: preferences)
        _model = State(initialValue: model)
        // The delegate is instantiated by the adaptor, so hand it the model here rather
        // than constructing a second one.
        AppDelegate.sharedModel = model
    }

    var body: some Scene {
        WindowGroup(id: "main") {
            RootView()
                .environment(model)
                .frame(minWidth: 900, minHeight: 560)
        }
        .defaultSize(width: 1180, height: 760)
        .commands { commands }

        Settings {
            PreferencesView(checkForUpdates: updateAction).environment(model)
        }
    }

    private var updateAction: (() -> Void)? {
        #if SPECTRA_SPARKLE
        { delegate.checkForUpdates() }
        #else
        nil
        #endif
    }

    @CommandsBuilder
    private var commands: some Commands {
        #if SPECTRA_SPARKLE
        CommandGroup(after: .appInfo) {
            Button("Check for Updates…") {
                delegate.checkForUpdates()
            }
        }
        #endif
        CommandGroup(after: .toolbar) {
            Button(model.isPaused ? "Resume Sampling" : "Pause Sampling") {
                model.isPaused.toggle()
            }
            .keyboardShortcut("p", modifiers: [.command])

            Toggle("Show Desktop Overlay", isOn: overlayBinding)
                .keyboardShortcut("o", modifiers: [.command, .shift])

            Toggle("Plain English", isOn: plainBinding)
                .keyboardShortcut("e", modifiers: [.command, .shift])
        }
    }

    private var overlayBinding: Binding<Bool> {
        Binding(
            get: { model.preferences.values.overlayEnabled },
            set: { model.preferences.values.overlayEnabled = $0 }
        )
    }

    private var plainBinding: Binding<Bool> {
        Binding(
            get: { model.preferences.values.languageMode == .plain },
            set: { model.preferences.values.languageMode = $0 ? .plain : .technical }
        )
    }
}

/// Owns the AppKit-side surfaces: the status item and the overlay panel.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Set from `SpectraApplication.init` before the delegate is created.
    nonisolated(unsafe) static var sharedModel: AppModel?

    #if SPECTRA_SPARKLE
    private lazy var updaterController = SPUStandardUpdaterController(
        startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil
    )

    func checkForUpdates() {
        guard updaterController.updater.canCheckForUpdates else { return }
        updaterController.checkForUpdates(nil)
    }
    #endif

    private var statusItem: StatusItemController?
    private var overlay: OverlayController?
    private var globalOverlayShortcut: GlobalOverlayShortcutController?
    private var syncTimer: Timer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard let model = Self.sharedModel else { return }

        if CommandLine.arguments.contains("--ui-smoke-test") {
            DispatchQueue.main.async {
                let passed = UISmokeTest.run()
                if passed {
                    NSApp.terminate(nil)
                } else {
                    exit(EXIT_FAILURE)
                }
            }
            return
        }

        NSApp.setActivationPolicy(.regular)

        model.start()

        let statusItem = StatusItemController(model: model)
        let overlay = OverlayController(model: model)
        self.statusItem = statusItem
        self.overlay = overlay
        globalOverlayShortcut = GlobalOverlayShortcutController { [weak self, weak model] in
            guard let self, let model else { return }
            model.preferences.values.overlayEnabled.toggle()
            self.applyPreferences(model)
        }

        applyPreferences(model)

        if CommandLine.arguments.contains("--benchmark-background") {
            NSApp.setActivationPolicy(.accessory)
            DispatchQueue.main.async {
                for window in NSApp.windows where !(window is NSPanel) {
                    window.close()
                }
            }
        }

        // AppKit surfaces are reconciled on a timer rather than through observation:
        // both are cheap idempotent updates, and this keeps the AppKit lifetime rules out
        // of the SwiftUI observation graph.
        let timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, let model = Self.sharedModel else { return }
                self.applyPreferences(model)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        syncTimer = timer
    }

    private func applyPreferences(_ model: AppModel) {
        statusItem?.setVisible(model.preferences.values.showMenuBar)
        overlay?.setVisible(model.preferences.values.overlayEnabled)
        overlay?.applyPreferences()
        let shortcut = model.preferences.values.isGlobalOverlayShortcutEnabled
            ? model.preferences.values.resolvedGlobalOverlayShortcut
            : nil
        model.globalShortcutStatus = globalOverlayShortcut?.sync(shortcut: shortcut) ?? .disabled
        model.updateMonitoringSurface(
            mainWindowVisible: NSApp.windows.contains {
                $0.isVisible && !$0.isMiniaturized && !($0 is NSPanel)
            },
            needsLiveProcessMetrics: needsLiveProcessMetrics(model.preferences.values)
        )
    }

    private func needsLiveProcessMetrics(_ preferences: Preferences) -> Bool {
        let menuBarNeedsTopProcess = preferences.showMenuBar
            && preferences.menuBarItems.contains { $0.metric == .topProcess }
        let overlayNeedsTopProcess = preferences.overlayEnabled
            && preferences.overlayItems.contains { $0.metric == .topProcess }
        return menuBarNeedsTopProcess || overlayNeedsTopProcess
    }

    func applicationWillTerminate(_ notification: Notification) {
        overlay?.saveFrame()
        Self.sharedModel?.baselines.save()
        Self.sharedModel?.stop()
    }

    /// Clicking the Dock icon with no window open should bring the monitor back.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        !flag
    }
}
