import Foundation

/// Something worth remembering that happened at a point in time (AGENTS.md section 82).
public struct TimelineEvent: Sendable, Identifiable, Equatable {
    public enum Kind: String, Sendable, CaseIterable {
        case memoryPressure, thermal, cpuSpike, swap
        case processStarted, processExited, wake, alert, anomaly

        public var symbol: String {
            switch self {
            case .memoryPressure: "memorychip"
            case .thermal: "thermometer.medium"
            case .cpuSpike: "cpu"
            case .swap: "arrow.left.arrow.right"
            case .processStarted: "plus.circle"
            case .processExited: "minus.circle"
            case .wake: "sunrise"
            case .alert: "bell.badge"
            case .anomaly: "chart.line.uptrend.xyaxis"
            }
        }
    }

    public enum Severity: Int, Sendable, Comparable {
        case info, notable, serious
        public static func < (lhs: Severity, rhs: Severity) -> Bool {
            lhs.rawValue < rhs.rawValue
        }
    }

    public let id: UUID
    public let date: Date
    public let kind: Kind
    public let title: String
    public let detail: String?
    public let severity: Severity
    /// A small, immutable sample of the processes that were busy at this exact moment.
    /// It is evidence of co-occurrence, not proof that a process caused the event.
    public let relatedProcesses: [TimelineProcessEvidence]

    public init(
        id: UUID = UUID(), date: Date, kind: Kind, title: String,
        detail: String? = nil, severity: Severity = .info,
        relatedProcesses: [TimelineProcessEvidence] = []
    ) {
        self.id = id
        self.date = date
        self.kind = kind
        self.title = title
        self.detail = detail
        self.severity = severity
        self.relatedProcesses = relatedProcesses
    }
}

/// A process measurement captured beside a timeline event. The stable identity lets the UI
/// inspect the current process only when it is still the same process, not a reused PID.
public struct TimelineProcessEvidence: Sendable, Identifiable, Equatable {
    public let identity: ProcessIdentity
    public var id: ProcessIdentity { identity }
    public let name: String
    public let cpuPercent: Double?
    public let memoryFootprint: UInt64?

    public init(
        identity: ProcessIdentity, name: String, cpuPercent: Double?, memoryFootprint: UInt64?
    ) {
        self.identity = identity
        self.name = name
        self.cpuPercent = cpuPercent
        self.memoryFootprint = memoryFootprint
    }
}

/// Nearby transitions around a selected event. This deliberately reports correlation,
/// never causation: the observations did happen near each other, but one did not
/// necessarily cause another.
public struct TimelineInvestigation: Sendable, Equatable {
    public let event: TimelineEvent
    public let preceding: [TimelineEvent]
    public let following: [TimelineEvent]

    public init(
        event: TimelineEvent, events: [TimelineEvent],
        leadIn: TimeInterval = 90, aftermath: TimeInterval = 30
    ) {
        self.event = event
        preceding = events
            .filter { $0.id != event.id && $0.date >= event.date.addingTimeInterval(-leadIn) && $0.date < event.date }
            .sorted { $0.date < $1.date }
        following = events
            .filter { $0.id != event.id && $0.date > event.date && $0.date <= event.date.addingTimeInterval(aftermath) }
            .sorted { $0.date < $1.date }
    }
}

/// Builds an annotated history of what changed, so "what happened just before my Mac got
/// slow" is answerable after the fact rather than only while watching.
///
/// The hard part is restraint. Six hundred processes churn constantly and every metric
/// wobbles; recording all of it produces a log nobody reads. Only **transitions** are
/// recorded (pressure or thermal state actually changing, CPU crossing into sustained
/// saturation), and process churn is limited to programs substantial enough to matter.
public final class TimelineRecorder {

    /// Ignore process launches below this, or the timeline fills with short-lived helpers.
    public static let processCPUFloor = 5.0
    public static let processMemoryFloor: UInt64 = 300_000_000
    public static let cpuSpikeThreshold = 0.85

    private var previousPressure: MemoryPressureLevel?
    private var previousThermal: ThermalSample.State?
    private var previousIdentities: Set<ProcessIdentity> = []
    private var wasSaturated = false
    private var events: [TimelineEvent] = []
    private let capacity: Int

    public init(capacity: Int = 500) {
        self.capacity = capacity
    }

    public var recorded: [TimelineEvent] { events }

    public func reset() {
        events.removeAll()
        previousPressure = nil
        previousThermal = nil
        previousIdentities = []
        wasSaturated = false
    }

    /// Records an externally-produced event, such as a fired alert.
    public func record(_ event: TimelineEvent) {
        append(event)
    }

    /// Examines one sample and records any transitions.
    @discardableResult
    public func observe(
        system: SystemSnapshot, processes: ProcessSnapshotSet?
    ) -> [TimelineEvent] {
        var produced: [TimelineEvent] = []
        let now = system.timestamp

        if let pressure = system.memory.pressureLevel.value {
            if let previous = previousPressure, previous != pressure {
                produced.append(
                    TimelineEvent(
                        date: now, kind: .memoryPressure,
                        title: "Memory pressure \(previous.displayName) -> \(pressure.displayName)",
                        detail: "Memory in use: \(Format.bytes(system.memory.used)).",
                        severity: pressure.severity > previous.severity
                            ? (pressure == .critical ? .serious : .notable) : .info
                    )
                )
            }
            previousPressure = pressure
        }

        let thermal = system.thermal.state
        if let previous = previousThermal, previous != thermal {
            produced.append(
                TimelineEvent(
                    date: now, kind: .thermal,
                    title: "Thermal state \(previous.displayName) -> \(thermal.displayName)",
                    detail: system.sensors.value?.cpuTemperature.value
                        .map { String(format: "CPU %.1f °C.", $0) },
                    severity: thermal.rawValue > previous.rawValue
                        ? (thermal == .critical ? .serious : .notable) : .info
                )
            )
        }
        previousThermal = thermal

        // Saturation is recorded on entry and exit, not every sample in between.
        if let busy = system.cpu.value?.total.busy {
            let saturated = busy >= Self.cpuSpikeThreshold
            if saturated != wasSaturated {
                let evidence = saturated ? processEvidence(from: processes) : []
                produced.append(
                    TimelineEvent(
                        date: now, kind: .cpuSpike,
                        title: saturated ? "CPU became saturated" : "CPU load returned to normal",
                        detail: "CPU at \(Format.percentFraction(busy)).",
                        severity: saturated ? .notable : .info,
                        relatedProcesses: evidence
                    )
                )
            }
            wasSaturated = saturated
        }

        if let processes {
            produced.append(contentsOf: processChurn(processes, now: now))
        }

        for event in produced { append(event) }
        return produced
    }

    /// A sleep/wake boundary invalidates counter-rate baselines. Keep the timeline itself,
    /// but discard its comparison state so a newly woken machine cannot create false
    /// pressure, thermal, CPU, or launch transitions.
    public func recordWake(at date: Date = Date()) {
        previousPressure = nil
        previousThermal = nil
        previousIdentities = []
        wasSaturated = false
        append(
            TimelineEvent(
                date: date, kind: .wake, title: "Mac woke from sleep",
                detail: "Rate baselines were reset to avoid a false post-wake spike."
            )
        )
    }

    private func processEvidence(from set: ProcessSnapshotSet?) -> [TimelineProcessEvidence] {
        guard let set else { return [] }
        return set.processes
            .filter { $0.cpuPercent.value != nil || $0.memoryFootprint.value != nil }
            .sorted { ($0.cpuPercent.value ?? 0) > ($1.cpuPercent.value ?? 0) }
            .prefix(3)
            .map {
                TimelineProcessEvidence(
                    identity: $0.identity, name: $0.name,
                    cpuPercent: $0.cpuPercent.value,
                    memoryFootprint: $0.memoryFootprint.value
                )
            }
    }

    private func processChurn(
        _ set: ProcessSnapshotSet, now: Date
    ) -> [TimelineEvent] {
        let identities = Set(set.processes.map(\.identity))
        defer { previousIdentities = identities }
        // The first sample establishes the population; every process would otherwise be
        // reported as newly started.
        guard !previousIdentities.isEmpty else { return [] }

        var produced: [TimelineEvent] = []
        let byIdentity = Dictionary(
            set.processes.map { ($0.identity, $0) }, uniquingKeysWith: { a, _ in a }
        )

        for identity in identities.subtracting(previousIdentities) {
            guard let process = byIdentity[identity], isNotable(process) else { continue }
            produced.append(
                TimelineEvent(
                    date: now, kind: .processStarted,
                    title: "\(process.name) started",
                    detail: process.cpuPercent.value.map { "Using \(Format.percent($0)) CPU." }
                )
            )
        }
        // Exits are only reported for processes that were substantial when last seen, which
        // requires having kept them; here we simply note the count to avoid a noisy log.
        let exited = previousIdentities.subtracting(identities)
        if exited.count > 20 {
            produced.append(
                TimelineEvent(
                    date: now, kind: .processExited,
                    title: "\(exited.count) processes exited",
                    detail: "A large number of processes ended at once."
                )
            )
        }
        return produced
    }

    private func isNotable(_ process: ProcessSnapshot) -> Bool {
        if process.isApplication { return true }
        if (process.cpuPercent.value ?? 0) >= Self.processCPUFloor { return true }
        if (process.memoryFootprint.value ?? 0) >= Self.processMemoryFloor { return true }
        return false
    }

    private func append(_ event: TimelineEvent) {
        events.insert(event, at: 0)
        if events.count > capacity { events.removeLast(events.count - capacity) }
    }
}

/// Favourites and ignore rules (AGENTS.md section 50).
///
/// Keyed on the same stable identity the baselines use, so a rule survives restarts and
/// pid changes.
public struct ProcessRules: Codable, Sendable, Equatable {
    public var favourites: Set<String>
    public var ignored: Set<String>

    public init(favourites: Set<String> = [], ignored: Set<String> = []) {
        self.favourites = favourites
        self.ignored = ignored
    }

    public func isFavourite(_ process: ProcessSnapshot) -> Bool {
        favourites.contains(BaselineStore.key(for: process))
    }

    public func isIgnored(_ process: ProcessSnapshot) -> Bool {
        ignored.contains(BaselineStore.key(for: process))
    }

    public mutating func toggleFavourite(_ process: ProcessSnapshot) {
        let key = BaselineStore.key(for: process)
        if favourites.contains(key) {
            favourites.remove(key)
        } else {
            favourites.insert(key)
            // A process cannot be both pinned and hidden.
            ignored.remove(key)
        }
    }

    public mutating func toggleIgnored(_ process: ProcessSnapshot) {
        let key = BaselineStore.key(for: process)
        if ignored.contains(key) {
            ignored.remove(key)
        } else {
            ignored.insert(key)
            favourites.remove(key)
        }
    }

    /// Applies the rules: favourites first, ignored hidden unless explicitly shown.
    ///
    /// Hiding is presentation only. Ignored processes still count toward system totals,
    /// because a hidden process is still using the machine.
    public func apply(
        to processes: [ProcessSnapshot], showIgnored: Bool
    ) -> [ProcessSnapshot] {
        let visible = showIgnored ? processes : processes.filter { !isIgnored($0) }
        guard !favourites.isEmpty else { return visible }
        let pinned = visible.filter { isFavourite($0) }
        let rest = visible.filter { !isFavourite($0) }
        return pinned + rest
    }
}
