import Foundation

/// A captured moment: the whole machine plus every process (AGENTS.md section 80).
public struct SystemSnapshotRecord: Sendable, Identifiable {
    public let id: UUID
    public let name: String
    public let capturedAt: Date
    public let system: SystemSnapshot
    public let processes: ProcessSnapshotSet

    public init(
        id: UUID = UUID(), name: String, capturedAt: Date,
        system: SystemSnapshot, processes: ProcessSnapshotSet
    ) {
        self.id = id
        self.name = name
        self.capturedAt = capturedAt
        self.system = system
        self.processes = processes
    }
}

/// One process's resource change between two snapshots.
public struct ProcessDelta: Sendable, Identifiable {
    public let identity: ProcessIdentity
    public let name: String
    public let cpuBefore: Double?
    public let cpuAfter: Double?
    public let memoryBefore: UInt64?
    public let memoryAfter: UInt64?

    public var id: ProcessIdentity { identity }

    /// Signed change, or nil when either side was never measured.
    public var cpuChange: Double? {
        guard let cpuBefore, let cpuAfter else { return nil }
        return cpuAfter - cpuBefore
    }

    public var memoryChange: Int64? {
        guard let memoryBefore, let memoryAfter else { return nil }
        return Int64(bitPattern: memoryAfter) - Int64(bitPattern: memoryBefore)
    }

    /// Ranking key: how much this process moved, normalising memory against CPU so one
    /// list can be ordered by "most changed" without one unit swamping the other.
    public var magnitude: Double {
        let cpu = abs(cpuChange ?? 0)
        let memoryGB = abs(Double(memoryChange ?? 0)) / 1_000_000_000
        return cpu + memoryGB * 10
    }

    public var summary: String {
        var parts: [String] = []
        if let before = cpuBefore, let after = cpuAfter, abs(after - before) >= 0.1 {
            parts.append("CPU \(Format.percent(before)) -> \(Format.percent(after))")
        }
        if let before = memoryBefore, let after = memoryAfter,
           abs(Int64(bitPattern: after) - Int64(bitPattern: before)) > 1_000_000 {
            parts.append("Memory \(Format.bytes(before)) -> \(Format.bytes(after))")
        }
        return parts.joined(separator: "   ")
    }
}

/// A whole-machine metric change.
public struct MetricDelta: Sendable, Identifiable {
    public let id: String
    public let label: String
    public let before: String
    public let after: String
    /// Signed change for ordering and colouring; nil when either side was unavailable.
    public let change: Double?
    public let formattedChange: String?

    public init(
        id: String, label: String, before: String, after: String,
        change: Double?, formattedChange: String?
    ) {
        self.id = id
        self.label = label
        self.before = before
        self.after = after
        self.change = change
        self.formattedChange = formattedChange
    }
}

/// Diffs two captured snapshots (AGENTS.md section 81).
///
/// Processes are matched on full `ProcessIdentity`, not pid, so a program that restarted
/// between captures appears correctly as one exit and one launch rather than as a process
/// whose usage mysteriously changed.
public struct SnapshotComparison: Sendable {
    public let before: SystemSnapshotRecord
    public let after: SystemSnapshotRecord
    public let started: [ProcessSnapshot]
    public let exited: [ProcessSnapshot]
    public let changed: [ProcessDelta]
    public let systemDeltas: [MetricDelta]

    public var elapsed: TimeInterval {
        after.capturedAt.timeIntervalSince(before.capturedAt)
    }

    public init(before: SystemSnapshotRecord, after: SystemSnapshotRecord) {
        self.before = before
        self.after = after

        let beforeByIdentity = Dictionary(
            before.processes.processes.map { ($0.identity, $0) }, uniquingKeysWith: { a, _ in a }
        )
        let afterByIdentity = Dictionary(
            after.processes.processes.map { ($0.identity, $0) }, uniquingKeysWith: { a, _ in a }
        )

        started = after.processes.processes
            .filter { beforeByIdentity[$0.identity] == nil }
            .sorted { ($0.cpuPercent.value ?? 0) > ($1.cpuPercent.value ?? 0) }

        exited = before.processes.processes
            .filter { afterByIdentity[$0.identity] == nil }
            .sorted { ($0.cpuPercent.value ?? 0) > ($1.cpuPercent.value ?? 0) }

        var deltas: [ProcessDelta] = []
        for (identity, afterProcess) in afterByIdentity {
            guard let beforeProcess = beforeByIdentity[identity] else { continue }
            let delta = ProcessDelta(
                identity: identity,
                name: afterProcess.name,
                cpuBefore: beforeProcess.cpuPercent.value,
                cpuAfter: afterProcess.cpuPercent.value,
                memoryBefore: beforeProcess.memoryFootprint.value,
                memoryAfter: afterProcess.memoryFootprint.value
            )
            // Only keep processes that actually moved.
            if delta.magnitude > 0.5 { deltas.append(delta) }
        }
        changed = deltas.sorted { $0.magnitude > $1.magnitude }

        systemDeltas = Self.systemDeltas(before: before.system, after: after.system)
    }

    private static func systemDeltas(
        before: SystemSnapshot, after: SystemSnapshot
    ) -> [MetricDelta] {
        var result: [MetricDelta] = []

        func percentDelta(
            _ id: String, _ label: String, _ lhs: Double?, _ rhs: Double?
        ) {
            guard let lhs, let rhs else { return }
            result.append(
                MetricDelta(
                    id: id, label: label,
                    before: Format.percent(lhs), after: Format.percent(rhs),
                    change: rhs - lhs,
                    formattedChange: signed(rhs - lhs) { Format.percent(abs($0)) }
                )
            )
        }
        func byteRateDelta(_ id: String, _ label: String, _ lhs: Double?, _ rhs: Double?) {
            guard let lhs, let rhs else { return }
            result.append(
                MetricDelta(
                    id: id, label: label,
                    before: Format.byteRate(lhs), after: Format.byteRate(rhs),
                    change: rhs - lhs,
                    formattedChange: signed(rhs - lhs) { Format.byteRate(abs($0)) }
                )
            )
        }

        percentDelta("cpu", "CPU", before.cpu.value.map { $0.total.busy * 100 },
                     after.cpu.value.map { $0.total.busy * 100 })
        percentDelta("memory", "Memory used",
                     before.memory.usedFraction * 100, after.memory.usedFraction * 100)
        percentDelta("gpu", "GPU", before.gpu.value?.deviceUtilization.value,
                     after.gpu.value?.deviceUtilization.value)
        byteRateDelta("diskRead", "Disk read",
                      before.disk.value?.readRate, after.disk.value?.readRate)
        byteRateDelta("diskWrite", "Disk write",
                      before.disk.value?.writeRate, after.disk.value?.writeRate)
        byteRateDelta("netIn", "Network in",
                      before.network.value?.bytesInRate, after.network.value?.bytesInRate)
        byteRateDelta("netOut", "Network out",
                      before.network.value?.bytesOutRate, after.network.value?.bytesOutRate)

        if let lhs = before.swap.value?.used, let rhs = after.swap.value?.used {
            let change = Double(rhs) - Double(lhs)
            result.append(
                MetricDelta(
                    id: "swap", label: "Swap used",
                    before: Format.bytes(lhs), after: Format.bytes(rhs),
                    change: change, formattedChange: signed(change) { Format.bytes(abs($0)) }
                )
            )
        }
        if let lhs = before.memory.pressureLevel.value, let rhs = after.memory.pressureLevel.value,
           lhs != rhs {
            result.append(
                MetricDelta(
                    id: "pressure", label: "Memory pressure",
                    before: lhs.displayName, after: rhs.displayName,
                    change: Double(rhs.severity - lhs.severity), formattedChange: nil
                )
            )
        }
        if before.thermal.state != after.thermal.state {
            result.append(
                MetricDelta(
                    id: "thermal", label: "Thermal state",
                    before: before.thermal.state.displayName,
                    after: after.thermal.state.displayName,
                    change: Double(after.thermal.state.rawValue - before.thermal.state.rawValue),
                    formattedChange: nil
                )
            )
        }
        return result
    }

    private static func signed(_ value: Double, _ format: (Double) -> String) -> String {
        (value >= 0 ? "+" : "-") + format(value)
    }
}
