import Observation
import SpectraCore

enum SettingsTab: String, CaseIterable, Identifiable {
    case general, appearance, assistant, overlay, alerts, processes

    var id: String { rawValue }
}

/// The small, explicit set of places the assistant may offer to open.
///
/// This is deliberately not a general command system. The model never receives an API,
/// closure, process controller, signal name, or filesystem handle. Its response is text;
/// a deterministic local router may attach one of these navigation suggestions afterward.
enum AssistantDestination: String, Equatable, Sendable {
    case overview, processes, cpu, memory, gpu, energy, disk, network, sensors
    case diagnostics, timeline, snapshots
    case menuBarSettings, assistantSettings, overlaySettings, alertSettings, processSettings, generalSettings

    var title: String {
        switch self {
        case .overview: "Open Overview"
        case .processes: "Open Processes"
        case .cpu: "Open CPU"
        case .memory: "Open Memory"
        case .gpu: "Open GPU"
        case .energy: "Open Energy"
        case .disk: "Open Disk"
        case .network: "Open Network"
        case .sensors: "Open Sensors"
        case .diagnostics: "Open Diagnostics"
        case .timeline: "Open Timeline"
        case .snapshots: "Open Snapshots"
        case .menuBarSettings: "Open Menu Bar Settings"
        case .assistantSettings: "Open Spectra AI Settings"
        case .overlaySettings: "Open Overlay Settings"
        case .alertSettings: "Open Alert Settings"
        case .processSettings: "Open Process Settings"
        case .generalSettings: "Open General Settings"
        }
    }

    var sidebarItem: SidebarItem? {
        switch self {
        case .overview: .overview
        case .processes: .processes
        case .cpu: .cpu
        case .memory: .memory
        case .gpu: .gpu
        case .energy: .energy
        case .disk: .disk
        case .network: .network
        case .sensors: .sensors
        case .diagnostics: .diagnostics
        case .timeline: .timeline
        case .snapshots: .snapshots
        case .menuBarSettings, .assistantSettings, .overlaySettings, .alertSettings,
             .processSettings, .generalSettings: nil
        }
    }

    var settingsTab: SettingsTab? {
        switch self {
        case .menuBarSettings: .appearance
        case .assistantSettings: .assistant
        case .overlaySettings: .overlay
        case .alertSettings: .alerts
        case .processSettings: .processes
        case .generalSettings: .general
        default: nil
        }
    }

    /// Configuration locations are stable product facts, not telemetry questions. Answer
    /// them locally so the language model cannot confuse a menu-bar-related process with
    /// Spectra's own settings.
    var configurationGuidance: String? {
        switch self {
        case .menuBarSettings:
            "Menu bar customization is in Settings, Appearance, Menu bar. Choose the metrics, their order, value or graph display, and graph width there."
        case .assistantSettings:
            "Spectra AI provider settings are in Settings, Spectra AI. Apple Intelligence runs on-device. OpenAI and Anthropic use their fixed endpoints and need a model plus API key. Compatible providers also need a base URL. API keys are stored in macOS Keychain."
        case .overlaySettings:
            "Overlay customization is in Settings, Overlay. Choose the layout, metrics, display style, graph width, opacity, and click-through behavior there."
        case .alertSettings:
            "Alert rules are in Settings, Alerts. Each rule can set its threshold, debounce duration, hysteresis, and cooldown."
        case .processSettings:
            "Process safety and confirmation preferences are in Settings, Processes. Process termination still requires the normal confirmation flow."
        case .generalSettings:
            "Sampling, polling, and launch preferences are in Settings, General."
        default:
            nil
        }
    }
}

/// Routes help questions to a page without asking the language model to execute code.
enum AssistantNavigationRouter {
    static func destination(for question: String) -> AssistantDestination? {
        let text = question.lowercased()

        if contains(text, any: ["menu bar", "menubar", "status item"]) {
            return .menuBarSettings
        }
        if contains(text, any: ["spectra ai", "assistant provider", "api key", "openai", "anthropic", "model identifier"]) {
            return .assistantSettings
        }
        if contains(text, any: ["overlay", "desktop widget", "click through"]) {
            return .overlaySettings
        }
        if contains(text, any: ["alert", "threshold", "notification"]) {
            return .alertSettings
        }
        if contains(text, any: ["sampling rate", "polling", "launch at login"]) {
            return .generalSettings
        }
        if contains(text, any: ["confirmation", "expert mode", "send signal"]) {
            return .processSettings
        }
        if contains(text, any: ["what is keeping", "won't sleep", "will not sleep",
                                "why is my mac slow", "diagnos"]) {
            return .diagnostics
        }
        if contains(text, any: ["snapshot", "compare before", "compare after"]) {
            return .snapshots
        }
        if contains(text, any: ["timeline", "what changed", "when did"]) {
            return .timeline
        }
        if contains(text, any: ["process", "pid", "quit", "kill", "force quit"]) {
            return .processes
        }
        if contains(text, any: ["memory", "ram", "swap", "compressed"]) { return .memory }
        if contains(text, any: ["gpu", "graphics"]) { return .gpu }
        if contains(text, any: ["battery", "energy", "power draw", "watts"]) { return .energy }
        if contains(text, any: ["temperature", "thermal", "fan", "sensor"]) { return .sensors }
        if contains(text, any: ["network", "upload", "download", "wifi", "ethernet"]) {
            return .network
        }
        if contains(text, any: ["disk", "read rate", "write rate", "storage activity"]) {
            return .disk
        }
        if contains(text, any: ["cpu", "processor", "load average"]) { return .cpu }
        if contains(text, any: ["overview", "health right now"]) { return .overview }
        return nil
    }

    private static func contains(_ text: String, any terms: [String]) -> Bool {
        terms.contains { text.contains($0) }
    }
}

@MainActor
@Observable
final class NavigationCoordinator {
    var sidebarSelection: SidebarItem = .overview
    var settingsSelection: SettingsTab = .general
    var requestedProcessIdentity: ProcessIdentity?

    func open(_ destination: AssistantDestination) {
        if let sidebarItem = destination.sidebarItem {
            sidebarSelection = sidebarItem
        }
        if let settingsTab = destination.settingsTab {
            settingsSelection = settingsTab
        }
    }

    func inspect(_ identity: ProcessIdentity) {
        requestedProcessIdentity = identity
        sidebarSelection = .processes
    }
}
