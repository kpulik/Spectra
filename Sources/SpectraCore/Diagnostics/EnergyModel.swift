import Darwin
import Foundation

/// Per-process energy estimate.
public struct ProcessEnergy: Sendable, Equatable {
    /// Unitless relative score. Comparable between processes on the same machine at the
    /// same moment; not comparable across machines.
    public let score: Double
    /// Estimated share of measured system power, in watts. Only present when the SMC
    /// reported total system power.
    public let estimatedWatts: Double?

    public init(score: Double, estimatedWatts: Double?) {
        self.score = score
        self.estimatedWatts = estimatedWatts
    }
}

/// Spectra's own energy model.
///
/// **This is not Apple's Energy Impact.** Apple computes that score with an unpublished
/// formula and exposes no API for it, so Spectra does not reproduce it or borrow its name.
/// What follows is a documented model built from metrics Spectra actually measures.
///
/// Two separate outputs, with very different standing:
///
/// 1. **Score** — a weighted sum of measured CPU time, GPU time, idle wakeups and disk
///    throughput. The weights below are heuristic. The score's purpose is *ranking*: it
///    answers "what is costing the most energy right now", which is the question users
///    actually ask. Treat the absolute number as meaningless.
///
/// 2. **Estimated watts** — anchored to a real measurement. The SMC reports total system
///    power draw (`PSTR`), and this apportions the *variable* part of that draw across
///    processes in proportion to their score. It is a real wattage divided by a heuristic
///    ratio, so it is an estimate of a share, not a per-process power measurement. Spectra
///    labels it that way everywhere it appears.
///
/// The idle floor matters: a Mac draws power with nothing running, and that baseline cannot
/// be attributed to any process. The model tracks the lowest total power it has observed
/// and only apportions what exceeds it.
public final class EnergyModel {

    // Heuristic weights. Published here so the number is inspectable rather than magic.
    // Rationale: on Apple Silicon a busy GPU can draw more than a busy CPU, so GPU time is
    // weighted above CPU time. Idle wakeups matter because each one blocks the deep idle
    // states that dominate low-load power, but a single wakeup is tiny, hence the small
    // per-wakeup coefficient. Disk transfer is the weakest contributor of the four.
    public static let cpuWeightPerPercent = 1.0
    public static let gpuWeightPerPercent = 1.5
    public static let wakeupWeightPerEvent = 0.02
    public static let diskWeightPerMBPerSecond = 0.3

    /// Lowest total system power seen this session, used as the unattributable baseline.
    private var observedIdleFloor: Double?

    public init() {}

    public func reset() { observedIdleFloor = nil }

    /// Raw demand for one process, before any normalisation.
    ///
    /// Returns nil when nothing about the process could be measured; a restricted process
    /// must not be scored 0, because 0 would rank it as certainly idle.
    public static func demand(
        cpuPercent: Double?, gpuPercent: Double?,
        idleWakeupsPerSecond: Double?, diskBytesPerSecond: Double?
    ) -> Double? {
        guard cpuPercent != nil || gpuPercent != nil || idleWakeupsPerSecond != nil
                || diskBytesPerSecond != nil
        else { return nil }

        var total = 0.0
        total += (cpuPercent ?? 0) * cpuWeightPerPercent
        total += (gpuPercent ?? 0) * gpuWeightPerPercent
        total += (idleWakeupsPerSecond ?? 0) * wakeupWeightPerEvent
        total += ((diskBytesPerSecond ?? 0) / 1_000_000) * diskWeightPerMBPerSecond
        return Swift.max(0, total)
    }

    /// Scores every process and, when total system power is known, apportions the variable
    /// part of it.
    ///
    /// - Parameter systemPowerWatts: total draw from the SMC, or nil if unavailable.
    public func evaluate(
        demands: [ProcessIdentity: Double],
        systemPowerWatts: Double?
    ) -> [ProcessIdentity: ProcessEnergy] {
        let totalDemand = demands.values.reduce(0, +)

        var attributableWatts: Double?
        if let systemPowerWatts, systemPowerWatts > 0 {
            let floor = observedIdleFloor.map { Swift.min($0, systemPowerWatts) } ?? systemPowerWatts
            observedIdleFloor = floor
            // Only the excess over the observed idle floor belongs to running work.
            attributableWatts = Swift.max(0, systemPowerWatts - floor)
        }

        var result: [ProcessIdentity: ProcessEnergy] = [:]
        result.reserveCapacity(demands.count)
        for (identity, demand) in demands {
            var watts: Double?
            if let attributableWatts, totalDemand > 0 {
                watts = attributableWatts * (demand / totalDemand)
            }
            result[identity] = ProcessEnergy(score: demand, estimatedWatts: watts)
        }
        return result
    }

    /// The baseline currently being treated as unattributable, for display.
    public var idleFloorWatts: Double? { observedIdleFloor }
}
