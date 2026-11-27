import Foundation

/// What an alert rule watches.
public enum AlertMetric: String, Sendable, Codable, CaseIterable, Identifiable {
    case cpuTotal, memoryUsed, memoryPressure, swapUsed
    case gpuUtilisation, diskWrite, diskRead, networkIn, networkOut
    case cpuTemperature, gpuTemperature, fanSpeed, systemPower
    case batteryLevel

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .cpuTotal: "CPU usage"
        case .memoryUsed: "Memory used"
        case .memoryPressure: "Memory pressure"
        case .swapUsed: "Swap used"
        case .gpuUtilisation: "GPU usage"
        case .diskWrite: "Disk write rate"
        case .diskRead: "Disk read rate"
        case .networkIn: "Network received"
        case .networkOut: "Network sent"
        case .cpuTemperature: "CPU temperature"
        case .gpuTemperature: "GPU temperature"
        case .fanSpeed: "Fan speed"
        case .systemPower: "System power draw"
        case .batteryLevel: "Battery level"
        }
    }

    public var unit: String {
        switch self {
        case .cpuTotal, .memoryUsed, .gpuUtilisation, .batteryLevel: "%"
        case .memoryPressure: "level"
        case .swapUsed, .diskWrite, .diskRead, .networkIn, .networkOut: "bytes"
        case .cpuTemperature, .gpuTemperature: "°C"
        case .fanSpeed: "RPM"
        case .systemPower: "W"
        }
    }

    /// Sensible starting threshold when the user adds this rule.
    public var suggestedThreshold: Double {
        switch self {
        case .cpuTotal: 90
        case .memoryUsed: 90
        case .memoryPressure: 2
        case .swapUsed: 4_000_000_000
        case .gpuUtilisation: 90
        case .diskWrite, .diskRead: 500_000_000
        case .networkIn, .networkOut: 50_000_000
        case .cpuTemperature: 95
        case .gpuTemperature: 95
        case .fanSpeed: 5000
        case .systemPower: 60
        case .batteryLevel: 20
        }
    }
}

public enum AlertComparison: String, Sendable, Codable, CaseIterable, Identifiable {
    case above, below
    public var id: String { rawValue }
    public var displayName: String { self == .above ? "rises above" : "falls below" }
}

/// A user-configured threshold rule.
public struct AlertRule: Sendable, Codable, Identifiable, Equatable {
    public var id: UUID
    public var metric: AlertMetric
    public var comparison: AlertComparison
    public var threshold: Double
    /// The condition must hold this long before firing. This is the debounce.
    public var duration: TimeInterval
    /// Minimum gap between repeat notifications for the same rule.
    public var cooldown: TimeInterval
    public var isEnabled: Bool

    public init(
        id: UUID = UUID(), metric: AlertMetric, comparison: AlertComparison = .above,
        threshold: Double, duration: TimeInterval = 10, cooldown: TimeInterval = 300,
        isEnabled: Bool = true
    ) {
        self.id = id
        self.metric = metric
        self.comparison = comparison
        self.threshold = threshold
        self.duration = duration
        self.cooldown = cooldown
        self.isEnabled = isEnabled
    }

    /// The value the metric must return to before the rule is considered clear.
    ///
    /// This is the hysteresis band. Without it a metric sitting exactly on the threshold
    /// re-arms and re-fires on every sample; the band means recovery has to be real.
    public var clearThreshold: Double {
        let band = Swift.max(abs(threshold) * AlertEngine.hysteresisFraction, AlertEngine.minimumHysteresis)
        return comparison == .above ? threshold - band : threshold + band
    }

    public func isBreaching(_ value: Double) -> Bool {
        comparison == .above ? value > threshold : value < threshold
    }

    /// True once the metric has recovered past the hysteresis band.
    public func isClear(_ value: Double) -> Bool {
        comparison == .above ? value < clearThreshold : value > clearThreshold
    }

    public var summary: String {
        let formatted = AlertEngine.format(threshold, for: metric)
        return "\(metric.displayName) \(comparison.displayName) \(formatted) for \(Int(duration))s"
    }
}

public struct AlertEvent: Sendable, Identifiable, Equatable {
    public enum Kind: String, Sendable { case triggered, resolved }

    public let id: UUID
    public let ruleID: UUID
    public let kind: Kind
    public let metric: AlertMetric
    public let value: Double
    public let date: Date
    public let message: String

    public init(
        id: UUID = UUID(), ruleID: UUID, kind: Kind, metric: AlertMetric,
        value: Double, date: Date, message: String
    ) {
        self.id = id
        self.ruleID = ruleID
        self.kind = kind
        self.metric = metric
        self.value = value
        self.date = date
        self.message = message
    }
}

/// Evaluates alert rules with debounce, hysteresis and cooldown (AGENTS.md section 51).
///
/// The brief's requirement is that `CPU > 90% for 10 seconds` is worth reporting and
/// `CPU briefly hit 91%` is not. Three separate mechanisms are needed for that, and they do
/// different jobs:
///
/// - **Debounce** — the condition must hold continuously for the rule's `duration` before
///   anything fires. A single spiky sample never alerts.
/// - **Hysteresis** — once firing, the rule only clears when the metric recovers past a
///   band *beyond* the threshold. Without it, a value hovering on the line resolves and
///   re-triggers endlessly.
/// - **Cooldown** — a minimum gap before the same rule can notify again, so a genuinely
///   sustained problem reports once rather than every sample.
public final class AlertEngine {

    /// Recovery band as a fraction of the threshold: 90% must fall to 85.5% to clear.
    public static let hysteresisFraction = 0.05
    /// Floor for the band, so small thresholds still get a usable margin.
    public static let minimumHysteresis = 1.0

    /// Where a rule currently sits.
    public enum Phase: Equatable, Sendable {
        case idle
        /// Breaching, but the debounce window has not elapsed.
        case pending(since: Date)
        /// Fired and not yet recovered.
        case firing(since: Date, lastNotified: Date)
    }

    private var phases: [UUID: Phase] = [:]

    public init() {}

    public func reset() { phases.removeAll() }

    public func phase(for rule: AlertRule) -> Phase { phases[rule.id] ?? .idle }

    /// Feeds one sample of one metric per rule and returns any events produced.
    ///
    /// - Parameter values: current value per metric; a metric with no reading is skipped
    ///   entirely rather than treated as zero, which would fire "below" rules spuriously.
    public func evaluate(
        rules: [AlertRule], values: [AlertMetric: Double], now: Date
    ) -> [AlertEvent] {
        var events: [AlertEvent] = []

        for rule in rules {
            guard rule.isEnabled else {
                phases[rule.id] = .idle
                continue
            }
            guard let value = values[rule.metric] else { continue }

            let phase = phases[rule.id] ?? .idle
            switch phase {
            case .idle:
                if rule.isBreaching(value) {
                    // Start the debounce window. A duration of 0 fires immediately.
                    if rule.duration <= 0 {
                        phases[rule.id] = .firing(since: now, lastNotified: now)
                        events.append(triggeredEvent(rule, value, now))
                    } else {
                        phases[rule.id] = .pending(since: now)
                    }
                }

            case .pending(let since):
                if !rule.isBreaching(value) {
                    // Condition lapsed before the window elapsed: this was a spike.
                    phases[rule.id] = .idle
                } else if now.timeIntervalSince(since) >= rule.duration {
                    phases[rule.id] = .firing(since: now, lastNotified: now)
                    events.append(triggeredEvent(rule, value, now))
                }

            case .firing(let since, let lastNotified):
                if rule.isClear(value) {
                    phases[rule.id] = .idle
                    events.append(
                        AlertEvent(
                            ruleID: rule.id, kind: .resolved, metric: rule.metric,
                            value: value, date: now,
                            message: "\(rule.metric.displayName) is back to \(Self.format(value, for: rule.metric))."
                        )
                    )
                } else if now.timeIntervalSince(lastNotified) >= rule.cooldown {
                    // Still bad, and the cooldown has expired: remind once.
                    phases[rule.id] = .firing(since: since, lastNotified: now)
                    events.append(triggeredEvent(rule, value, now, stillBreaching: true))
                }
            }
        }
        return events
    }

    private func triggeredEvent(
        _ rule: AlertRule, _ value: Double, _ now: Date, stillBreaching: Bool = false
    ) -> AlertEvent {
        let formatted = Self.format(value, for: rule.metric)
        let verb = rule.comparison == .above ? "above" : "below"
        let message = stillBreaching
            ? "\(rule.metric.displayName) is still \(verb) \(Self.format(rule.threshold, for: rule.metric)), now \(formatted)."
            : "\(rule.metric.displayName) went \(verb) \(Self.format(rule.threshold, for: rule.metric)) and stayed there for \(Int(rule.duration))s. Now \(formatted)."
        return AlertEvent(
            ruleID: rule.id, kind: .triggered, metric: rule.metric,
            value: value, date: now, message: message
        )
    }

    /// Formats a value in the metric's own units.
    public static func format(_ value: Double, for metric: AlertMetric) -> String {
        switch metric {
        case .cpuTotal, .memoryUsed, .gpuUtilisation, .batteryLevel:
            return Format.percent(value)
        case .memoryPressure:
            return MemoryPressureLevel(rawValue: Int(value) == 3 ? 4 : Int(value))?.displayName
                ?? "level \(Int(value))"
        case .swapUsed, .diskWrite, .diskRead, .networkIn, .networkOut:
            return Format.bytes(value)
        case .cpuTemperature, .gpuTemperature:
            return String(format: "%.1f °C", value)
        case .fanSpeed:
            return String(format: "%.0f RPM", value)
        case .systemPower:
            return String(format: "%.1f W", value)
        }
    }

    /// Extracts the current value of every alertable metric from a snapshot.
    public static func values(
        from system: SystemSnapshot?
    ) -> [AlertMetric: Double] {
        guard let system else { return [:] }
        var values: [AlertMetric: Double] = [:]

        if let cpu = system.cpu.value { values[.cpuTotal] = cpu.total.busy * 100 }
        values[.memoryUsed] = system.memory.usedFraction * 100
        // Severity, not the raw enum value, so "above 1" means "worse than normal".
        if let pressure = system.memory.pressureLevel.value {
            values[.memoryPressure] = Double(pressure.severity)
        }
        if let swap = system.swap.value { values[.swapUsed] = Double(swap.used) }
        if let gpu = system.gpu.value?.deviceUtilization.value { values[.gpuUtilisation] = gpu }
        if let disk = system.disk.value {
            values[.diskWrite] = disk.writeRate
            values[.diskRead] = disk.readRate
        }
        if let network = system.network.value {
            values[.networkIn] = network.bytesInRate
            values[.networkOut] = network.bytesOutRate
        }
        if let sensors = system.sensors.value {
            if let cpuTemp = sensors.cpuTemperature.value { values[.cpuTemperature] = cpuTemp }
            if let gpuTemp = sensors.gpuTemperature.value { values[.gpuTemperature] = gpuTemp }
            if let power = sensors.systemPower.value { values[.systemPower] = power }
            if let fastest = sensors.fans.map(\.actual).max() { values[.fanSpeed] = fastest }
        }
        if let battery = system.power.value?.percentage.value { values[.batteryLevel] = battery }
        return values
    }
}
