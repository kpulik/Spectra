import Foundation
import Observation
import SpectraCore

/// Technical vs plain-English presentation (AGENTS.md sections 18 and 43).
enum LanguageMode: String, Codable, CaseIterable, Identifiable {
    case technical, plain
    var id: String { rawValue }
    var displayName: String { self == .technical ? "Technical" : "Plain English" }
}

/// A metric that can appear in the menu bar or the overlay. One shared vocabulary so both
/// surfaces stay in step.
enum MetricKind: String, Codable, CaseIterable, Identifiable {
    case cpu, memory, memoryPressure, gpu, networkIn, networkOut
    case diskRead, diskWrite, thermal, battery, topProcess
    // Added once the sensor layer existed; new cases only, so stored preferences from
    // earlier versions still decode.
    case systemPower, cpuTemperature, gpuTemperature, fanSpeed
    case swapUsed, diskTotal, networkTotal, batteryTime

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .cpu: "CPU"
        case .memory: "Memory"
        case .memoryPressure: "Memory pressure"
        case .gpu: "GPU"
        case .networkIn: "Network in"
        case .networkOut: "Network out"
        case .diskRead: "Disk read"
        case .diskWrite: "Disk write"
        case .thermal: "Thermal state"
        case .battery: "Battery"
        case .topProcess: "Top process"
        case .systemPower: "Power draw"
        case .cpuTemperature: "CPU temperature"
        case .gpuTemperature: "GPU temperature"
        case .fanSpeed: "Fan speed"
        case .swapUsed: "Swap used"
        case .diskTotal: "Disk total"
        case .networkTotal: "Network total"
        case .batteryTime: "Battery time"
        }
    }

    /// Metrics whose graph has a natural 0-100 scale.
    var isPercentage: Bool {
        switch self {
        case .cpu, .memory, .gpu, .battery: true
        default: false
        }
    }

    var shortLabel: String {
        switch self {
        case .cpu: "CPU"
        case .memory: "MEM"
        case .memoryPressure: "PRES"
        case .gpu: "GPU"
        case .networkIn: "NET↓"
        case .networkOut: "NET↑"
        case .diskRead: "DSK R"
        case .diskWrite: "DSK W"
        case .thermal: "TEMP"
        case .battery: "BATT"
        case .topProcess: "TOP"
        case .systemPower: "PWR"
        case .cpuTemperature: "TCPU"
        case .gpuTemperature: "TGPU"
        case .fanSpeed: "FAN"
        case .swapUsed: "SWAP"
        case .diskTotal: "DISK"
        case .networkTotal: "NET"
        case .batteryTime: "TIME"
        }
    }
}

enum OverlayLayout: String, Codable, CaseIterable, Identifiable {
    case compact, expanded
    var id: String { rawValue }
    var displayName: String { self == .compact ? "Compact" : "Expanded" }
}

/// Everything Spectra persists (AGENTS.md section 88).
struct Preferences: Codable, Equatable {
    var languageMode: LanguageMode = .technical
    /// Safe Mode is the default; Expert Mode is opt-in (section 75).
    var expertMode = false
    var unitSystem: ByteUnitSystem = .binary

    var pollingPreset: PollingPreset = .normal
    var processPollingPreset: PollingPreset = .balanced

    var confirmBeforeQuit = true
    var confirmForceQuit = true

    var showMenuBar = true
    var menuBarMode: MenuBarMode = .combined
    var menuBarItems: [MetricItem] = [
        MetricItem(metric: .cpu, style: .valueAndGraph),
        MetricItem(metric: .memory, style: .value),
    ]

    var overlayEnabled = false
    var overlayLayout: OverlayLayout = .compact
    var overlayOpacity: Double = 0.85
    var overlayClickThrough = false
    var overlayAlwaysOnTop = true
    var overlayCornerRadius: Double = 12
    /// Optional storage keeps preferences written by older builds decodable. A missing
    /// value means the safe default, Command-Shift-O; `false` explicitly disables it.
    var globalOverlayShortcutEnabled: Bool?
    var globalOverlayShortcut: GlobalOverlayShortcut?
    var overlayItems: [MetricItem] = [
        MetricItem(metric: .cpu, style: .valueAndGraph),
        MetricItem(metric: .memory, style: .valueAndGraph),
        MetricItem(metric: .networkIn, style: .value),
        MetricItem(metric: .networkOut, style: .value),
    ]
    /// Saved frame, so the overlay returns where the user left it (section 24).
    var overlayFrame: [Double]?

    var isGlobalOverlayShortcutEnabled: Bool {
        get { globalOverlayShortcutEnabled ?? true }
        set { globalOverlayShortcutEnabled = newValue }
    }

    var resolvedGlobalOverlayShortcut: GlobalOverlayShortcut {
        get { globalOverlayShortcut ?? .commandShiftO }
        set { globalOverlayShortcut = newValue }
    }

    var graphWindowSeconds: Double = 60
    var historyRetentionEnabled = true

    /// Per-process network needs a `nettop` helper process, so it is opt-in.
    var perProcessNetworkEnabled = false
    var launchAtLogin = false

    var alertRules: [AlertRule] = []
    var alertNotificationsEnabled = true

    /// Pinned and hidden processes (AGENTS.md section 50).
    var processRules = ProcessRules()
    var showIgnoredProcesses = false

    var rates: SamplingRates {
        SamplingRates(
            system: pollingPreset.interval,
            processes: processPollingPreset.interval,
            history: max(5, pollingPreset.interval * 5)
        ).clamped()
    }
}

/// Observable preferences backed by `UserDefaults`.
@MainActor
@Observable
final class PreferencesStore {
    private static let key = "com.spectra.preferences"
    private let persistChanges: Bool

    var values: Preferences {
        didSet {
            guard values != oldValue else { return }
            Format.unitSystem = values.unitSystem
            save()
        }
    }

    init(initialValues: Preferences? = nil, persistChanges: Bool = true) {
        self.persistChanges = persistChanges
        if let initialValues {
            values = initialValues
        } else if let data = UserDefaults.standard.data(forKey: Self.key),
           let decoded = try? JSONDecoder().decode(Preferences.self, from: data) {
            values = decoded
        } else {
            values = Preferences()
        }
        Format.unitSystem = values.unitSystem
    }

    private func save() {
        guard persistChanges else { return }
        guard let data = try? JSONEncoder().encode(values) else { return }
        UserDefaults.standard.set(data, forKey: Self.key)
    }

    func reset() {
        values = Preferences()
    }
}
