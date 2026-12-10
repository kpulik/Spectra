import SwiftUI
import SpectraCore

/// Settings (AGENTS.md section 65).
struct PreferencesView: View {
    @Environment(AppModel.self) private var model
    var checkForUpdates: (() -> Void)? = nil

    var body: some View {
        @Bindable var navigation = model.navigation

        TabView(selection: $navigation.settingsSelection) {
            GeneralSettings(checkForUpdates: checkForUpdates)
                .tabItem { Label("General", systemImage: "gearshape") }
                .tag(SettingsTab.general)
            AppearanceSettings()
                .tabItem { Label("Appearance", systemImage: "paintbrush") }
                .tag(SettingsTab.appearance)
            AssistantProviderSettingsView()
                .tabItem { Label("Spectra AI", systemImage: "sparkles") }
                .tag(SettingsTab.assistant)
            OverlaySettings()
                .tabItem { Label("Overlay", systemImage: "rectangle.on.rectangle") }
                .tag(SettingsTab.overlay)
            AlertSettings()
                .tabItem { Label("Alerts", systemImage: "bell") }
                .tag(SettingsTab.alerts)
            ProcessSettings()
                .tabItem { Label("Processes", systemImage: "list.bullet") }
                .tag(SettingsTab.processes)
        }
        .frame(width: 560, height: 430)
        .environment(model)
    }
}

private struct AssistantProviderSettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var apiKey = ""
    @State private var keySaved = false
    @State private var keyError: String?
    @State private var showPrivacy = false

    var body: some View {
        @Bindable var settings = model.assistantSettings
        let provider = settings.values.provider

        Form {
            Section {
                Picker("Provider", selection: $settings.values.provider) {
                    ForEach(AssistantProvider.allCases) { provider in
                        Text(provider.displayName).tag(provider)
                    }
                }
                Text(provider == .appleIntelligence
                     ? "Runs on-device. Spectra sends no telemetry to a server."
                     : "Every request shows the endpoint and exact data for your approval before sending. The assistant has no control tools.")
                    .font(Theme.caption)
                    .foregroundStyle(.secondary)
            } header: {
                Text("Provider")
            }

            if provider.requiresAPIKey {
                Section {
                    if provider.requiresCustomBaseURL {
                        TextField("Base URL", text: $settings.values.baseURL)
                    }
                    TextField("Model identifier", text: $settings.values.model)
                    SecureField("API key", text: $apiKey)
                    HStack {
                        Button("Save API Key") { saveKey(for: provider) }
                            .disabled(apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        if keySaved {
                            Text("Saved in macOS Keychain")
                                .font(Theme.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Remove Saved Key", role: .destructive) { removeKey(for: provider) }
                            .disabled(!keySaved)
                    }
                    if let keyError {
                        Text(keyError).font(Theme.caption).foregroundStyle(.orange)
                    }
                } header: {
                    Text(providerConfigurationTitle(provider))
                } footer: {
                    Text(providerConfigurationHelp(provider))
                }
            }

            Section {
                Text("Spectra AI only explains and offers navigation. Spectra itself can quit, force quit, or signal processes through the separate confirmation flow.")
                    .font(Theme.caption)
                    .foregroundStyle(.tertiary)
                Button("Privacy & Controls…") { showPrivacy = true }
            } header: {
                Text("Safety boundary")
            }
        }
        .formStyle(.grouped)
        .sheet(isPresented: $showPrivacy) { TrustCenterView() }
        .onAppear {
            if provider.requiresCustomBaseURL, settings.values.baseURL.isEmpty {
                settings.values.baseURL = provider.defaultBaseURL
            }
            loadKey(for: provider)
        }
        .onChange(of: settings.values.provider) { _, newProvider in
            if !newProvider.requiresCustomBaseURL {
                settings.values.baseURL = ""
            } else if settings.values.baseURL.isEmpty {
                settings.values.baseURL = newProvider.defaultBaseURL
            }
            loadKey(for: newProvider)
            model.refreshAssistant()
        }
        .onChange(of: settings.values.model) { _, _ in model.refreshAssistant() }
        .onChange(of: settings.values.baseURL) { _, _ in model.refreshAssistant() }
    }

    private func loadKey(for provider: AssistantProvider) {
        apiKey = ""
        keyError = nil
        keySaved = AssistantKeychain.apiKey(for: provider) != nil
    }

    private func saveKey(for provider: AssistantProvider) {
        do {
            try AssistantKeychain.save(apiKey.trimmingCharacters(in: .whitespacesAndNewlines), for: provider)
            apiKey = ""
            keySaved = true
            keyError = nil
            model.refreshAssistant()
        } catch { keyError = error.localizedDescription }
    }

    private func removeKey(for provider: AssistantProvider) {
        do {
            try AssistantKeychain.remove(for: provider)
            keySaved = false
            keyError = nil
            model.refreshAssistant()
        } catch { keyError = error.localizedDescription }
    }

    private func providerConfigurationTitle(_ provider: AssistantProvider) -> String {
        switch provider {
        case .openAI: "OpenAI API"
        case .anthropic: "Anthropic API"
        case .openAICompatible: "OpenAI-compatible API"
        case .anthropicCompatible: "Anthropic-compatible API"
        case .appleIntelligence: ""
        }
    }

    private func providerConfigurationHelp(_ provider: AssistantProvider) -> String {
        switch provider {
        case .openAI:
            "Uses OpenAI's fixed API endpoint. Choose a model identifier and save an API key."
        case .anthropic:
            "Uses Anthropic's fixed API endpoint. Choose a model identifier and save an API key."
        case .openAICompatible:
            "Works with Chat Completions-compatible providers, including self-hosted or local servers."
        case .anthropicCompatible:
            "Works with Anthropic Messages-compatible providers, including self-hosted or local servers."
        case .appleIntelligence:
            ""
        }
    }
}

private struct GeneralSettings: View {
    @Environment(AppModel.self) private var model
    @State private var launchError: String?
    let checkForUpdates: (() -> Void)?

    var body: some View {
        @Bindable var preferences = model.preferences

        Form {
            Section("Software Updates") {
                if let checkForUpdates {
                    Button("Check for Updates…", action: checkForUpdates)
                        .accessibilityIdentifier("software-updates-check")
                } else {
                    Text("Updates aren’t enabled in this build. To enable them, use the build-with-updates script.")
                        .font(Theme.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section {
                Picker("System sampling", selection: $preferences.values.pollingPreset) {
                    ForEach(PollingPreset.allCases) { Text($0.displayName).tag($0) }
                }
                Picker("Process sampling", selection: $preferences.values.processPollingPreset) {
                    ForEach(PollingPreset.allCases) { Text($0.displayName).tag($0) }
                }
                if preferences.values.pollingPreset.warnsAboutOverhead
                    || preferences.values.processPollingPreset.warnsAboutOverhead {
                    Label(
                        "Very high sampling rates increase Spectra's own CPU usage. Apple documents the same trade-off for Activity Monitor.",
                        systemImage: "exclamationmark.triangle"
                    )
                    .font(Theme.caption)
                    .foregroundStyle(.orange)
                }
                Text("Process enumeration is the expensive one, so it defaults slower than the system counters.")
                    .font(Theme.caption)
                    .foregroundStyle(.tertiary)
            } header: {
                Text("Update rate")
            }

            Section {
                Picker("Default language", selection: $preferences.values.languageMode) {
                    ForEach(LanguageMode.allCases) { Text($0.displayName).tag($0) }
                }
                Toggle("Expert Mode", isOn: $preferences.values.expertMode)
                Text(preferences.values.expertMode
                     ? "Advanced Unix signals and low-level details are shown."
                     : "Safe Mode: advanced signals are hidden and destructive actions explain their consequences.")
                    .font(Theme.caption)
                    .foregroundStyle(.tertiary)
            } header: {
                Text("Mode")
            }

            Section {
                Toggle("Per-process network monitoring", isOn: $preferences.values.perProcessNetworkEnabled)
                Text("""
                    macOS has no public API for per-process network traffic, so Spectra runs \
                    the built-in nettop tool as a helper process. It reports traffic for \
                    system processes that other APIs will not, and takes a few seconds to \
                    produce its first reading. Off by default because it starts a subprocess.
                    """)
                    .font(Theme.caption)
                    .foregroundStyle(.tertiary)
            } header: {
                Text("Network attribution")
            }

            Section {
                Toggle("Launch at login", isOn: $preferences.values.launchAtLogin)
                Text(LaunchAtLogin.statusDescription)
                    .font(Theme.caption)
                    .foregroundStyle(.tertiary)
                if let error = launchError {
                    Text(error).font(Theme.caption).foregroundStyle(.orange)
                }
            } header: {
                Text("Startup")
            }

            Section {
                Toggle("Keep history", isOn: $preferences.values.historyRetentionEnabled)
                Button("Reset all settings") { model.preferences.reset() }
            } header: {
                Text("Data")
            }
        }
        .formStyle(.grouped)
        .onChange(of: preferences.values.pollingPreset) { _, _ in model.restartSampling() }
        .onChange(of: preferences.values.processPollingPreset) { _, _ in model.restartSampling() }
        .onChange(of: preferences.values.perProcessNetworkEnabled) { _, enabled in
            model.setNetworkMonitoring(enabled)
        }
        .onChange(of: preferences.values.launchAtLogin) { _, enabled in
            launchError = LaunchAtLogin.setEnabled(enabled)
            // Registration can fail (an unsigned build cannot register); do not leave the
            // toggle claiming something that did not happen.
            if launchError != nil { preferences.values.launchAtLogin = LaunchAtLogin.isEnabled }
        }
    }
}

private struct AppearanceSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var preferences = model.preferences

        Form {
            Section {
                Picker("Byte units", selection: $preferences.values.unitSystem) {
                    ForEach(ByteUnitSystem.allCases, id: \.self) { Text($0.displayName).tag($0) }
                }
                Text("""
                    Applies to every byte figure in the app so units are never mixed. Binary \
                    matches how memory is normally quoted: a Mac sold as 24 GB shows as 24 GiB.
                    """)
                    .font(Theme.caption)
                    .foregroundStyle(.tertiary)
            } header: {
                Text("Units")
            }

            Section {
                Picker("Graph window", selection: $preferences.values.graphWindowSeconds) {
                    Text("30 seconds").tag(30.0)
                    Text("1 minute").tag(60.0)
                    Text("5 minutes").tag(300.0)
                    Text("15 minutes").tag(900.0)
                    Text("30 minutes").tag(1800.0)
                    Text("1 hour").tag(3600.0)
                }
            } header: {
                Text("Graphs")
            }

            Section {
                Toggle("Show in menu bar", isOn: $preferences.values.showMenuBar)
                Picker("Arrangement", selection: $preferences.values.menuBarMode) {
                    ForEach(MenuBarMode.allCases) { Text($0.displayName).tag($0) }
                }
                Text(preferences.values.menuBarMode.explanation)
                    .font(Theme.caption)
                    .foregroundStyle(.tertiary)
            } header: {
                Text("Menu bar")
            }

            MetricItemEditor(
                items: $preferences.values.menuBarItems,
                footer: """
                    Each metric can show its value, a live graph, or both, with its own \
                    graph width. Menu bar space is limited, so graphs and long values add \
                    up quickly; the item resizes itself to exactly what you choose.
                    """
            )
        }
        .formStyle(.grouped)
    }
}

private struct OverlaySettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var preferences = model.preferences

        Form {
            Section {
                Toggle("Show desktop overlay", isOn: $preferences.values.overlayEnabled)
                Button(model.isOverlayEditing ? "Done editing overlay" : "Edit overlay") {
                    if !model.isOverlayEditing { preferences.values.overlayEnabled = true }
                    model.isOverlayEditing.toggle()
                }
                Picker("Layout", selection: $preferences.values.overlayLayout) {
                    ForEach(OverlayLayout.allCases) { Text($0.displayName).tag($0) }
                }
                Toggle("Always on top", isOn: $preferences.values.overlayAlwaysOnTop)
                Toggle("Click through", isOn: $preferences.values.overlayClickThrough)
                Text(preferences.values.overlayClickThrough
                     ? "Clicks pass through the overlay to whatever is behind it. You cannot drag it in this mode."
                     : "The overlay is interactive and can be dragged.")
                    .font(Theme.caption)
                    .foregroundStyle(.tertiary)
                if model.isOverlayEditing {
                    Text("Editing temporarily turns off click-through. Drag cards to reorder them, use the controls to add or remove metrics, and drag the lower-right handle to resize.")
                        .font(Theme.caption)
                        .foregroundStyle(.secondary)
                }

                Toggle("Global show or hide shortcut", isOn: Binding(
                    get: { preferences.values.isGlobalOverlayShortcutEnabled },
                    set: { preferences.values.isGlobalOverlayShortcutEnabled = $0 }
                ))
                if preferences.values.isGlobalOverlayShortcutEnabled {
                    Picker("Shortcut", selection: Binding(
                        get: { preferences.values.resolvedGlobalOverlayShortcut },
                        set: { preferences.values.resolvedGlobalOverlayShortcut = $0 }
                    )) {
                        ForEach(GlobalOverlayShortcut.allCases) { shortcut in
                            Text("\(shortcut.symbol)  \(shortcut.displayName)").tag(shortcut)
                        }
                    }
                }
                Text(model.globalShortcutStatus.message)
                    .font(Theme.caption)
                    .foregroundStyle(globalShortcutStatusColor)
            } header: {
                Text("Behaviour")
            }

            Section {
                HStack {
                    Text("Opacity")
                    Slider(value: $preferences.values.overlayOpacity, in: 0.2...1)
                    Text(Format.percentFraction(preferences.values.overlayOpacity))
                        .font(Theme.tableValue)
                        .frame(width: 44, alignment: .trailing)
                }
                HStack {
                    Text("Corner radius")
                    Slider(value: $preferences.values.overlayCornerRadius, in: 0...24)
                    Text("\(Int(preferences.values.overlayCornerRadius))")
                        .font(Theme.tableValue)
                        .frame(width: 44, alignment: .trailing)
                }
                Button("Reset position") { model.preferences.values.overlayFrame = nil }
            } header: {
                Text("Appearance")
            }

            MetricItemEditor(
                items: $preferences.values.overlayItems,
                footer: """
                    Each metric can use its own graph width. The overlay resizes itself to \
                    fit whatever you pick, so adding a graph or another metric never clips \
                    the content or leaves an empty margin.
                    """
            )
        }
        .formStyle(.grouped)
    }

    private var globalShortcutStatusColor: Color {
        switch model.globalShortcutStatus {
        case .unavailable: .orange
        case .active, .disabled: .gray
        }
    }
}

private struct ProcessSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var preferences = model.preferences

        Form {
            Section {
                Toggle("Confirm before quitting a process", isOn: $preferences.values.confirmBeforeQuit)
                Toggle("Always confirm force quit", isOn: $preferences.values.confirmForceQuit)
                Text("""
                    System, critical and unidentified processes always require confirmation, \
                    regardless of these settings.
                    """)
                    .font(Theme.caption)
                    .foregroundStyle(.tertiary)
            } header: {
                Text("Confirmations")
            }

            Section {
                Text("""
                    Spectra runs without elevated privileges. macOS will refuse attempts to \
                    signal processes owned by root or another user, and Spectra reports the \
                    refusal rather than pretending the action succeeded.
                    """)
                    .font(Theme.caption)
                    .foregroundStyle(.secondary)
            } header: {
                Text("Authorization")
            }
        }
        .formStyle(.grouped)
    }
}
