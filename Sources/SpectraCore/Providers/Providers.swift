import Foundation

/// Data-provider seams (AGENTS.md section 3). The sampling engine depends on these, not
/// on concrete collectors, so tests can substitute deterministic fakes.
public protocol SystemMetricsProviding: AnyObject {
    func sample(at time: Date) -> SystemSnapshot
    /// Drops interval state so the next sample starts a fresh delta. Called on wake.
    func reset()
}

public protocol ProcessMetricsProviding: AnyObject {
    func sampleProcesses(at time: Date) -> ProcessSnapshotSet
    func reset()
}

/// Converts a monotonically increasing counter into a per-second rate.
///
/// Every throughput number in Spectra goes through this type, which is the single place
/// that enforces AGENTS.md section 59: rates are deltas over elapsed time, never an
/// instantaneous reading. It also refuses to emit a value when the counter moves
/// backwards (device replaced, interface recycled, counter wrap) or when the clock jump
/// is implausible, which is what stops a three-hour sleep from rendering as a giant fake
/// spike (section 86).
public struct RateTracker: Sendable {
    private var previousValue: UInt64?
    private var previousTime: Date?

    /// Beyond this gap the delta is treated as spanning a sleep and discarded.
    public static let maximumPlausibleInterval: TimeInterval = 60

    public init() {}

    public mutating func rate(for value: UInt64, at time: Date) -> Availability<Double> {
        defer {
            previousValue = value
            previousTime = time
        }
        guard let pv = previousValue, let pt = previousTime else {
            return .unavailable(.warmingUp)
        }
        let elapsed = time.timeIntervalSince(pt)
        guard elapsed > 0 else { return .unavailable(.warmingUp) }
        guard elapsed <= Self.maximumPlausibleInterval else {
            // Long gap: almost certainly sleep/wake. Reseed instead of inventing a spike.
            return .unavailable(.warmingUp)
        }
        guard value >= pv else {
            // Counter went backwards; reseed rather than emit a negative or huge rate.
            return .unavailable(.warmingUp)
        }
        return .available(Double(value - pv) / elapsed)
    }

    public mutating func reset() {
        previousValue = nil
        previousTime = nil
    }
}
