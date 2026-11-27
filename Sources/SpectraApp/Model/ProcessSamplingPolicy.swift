import Foundation

/// Keeps the expensive full process enumeration out of the background when no visible
/// surface needs live per-process data. System counters keep their user-selected cadence.
enum ProcessSamplingPolicy {
    static let backgroundFloor: TimeInterval = 5

    static func interval(
        configured: TimeInterval,
        mainWindowVisible: Bool,
        needsLiveProcessMetrics: Bool
    ) -> TimeInterval {
        guard !mainWindowVisible, !needsLiveProcessMetrics else { return configured }
        return Swift.max(configured, backgroundFloor)
    }
}
