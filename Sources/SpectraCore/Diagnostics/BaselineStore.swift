import Foundation

/// What Spectra has learned about one program's normal resource use.
public struct ProcessBaseline: Codable, Sendable, Equatable {
    public var key: String
    public var displayName: String
    public var cpuMean: Double
    public var cpuVariance: Double
    public var memoryMean: Double
    public var memoryVariance: Double
    public var sampleCount: Int
    public var lastSeen: Date

    public var cpuStandardDeviation: Double { cpuVariance > 0 ? cpuVariance.squareRoot() : 0 }
    public var memoryStandardDeviation: Double {
        memoryVariance > 0 ? memoryVariance.squareRoot() : 0
    }
}

/// A currently-observed value that is out of character for this program.
public struct BaselineAnomaly: Sendable, Identifiable, Equatable {
    public enum Metric: String, Sendable { case cpu, memory }

    public let id: String
    public let processName: String
    public let metric: Metric
    public let current: Double
    public let typical: Double
    public let sampleCount: Int

    /// How many times the usual value this is.
    public var ratio: Double { typical > 0 ? current / typical : 0 }

    public var description: String {
        let multiplier = String(format: "%.1f", ratio)
        switch metric {
        case .cpu:
            return "\(processName) is using \(multiplier)× its usual CPU "
                + "(\(Format.percent(current)) versus \(Format.percent(typical)) typical)."
        case .memory:
            return "\(processName) is using \(multiplier)× its usual memory "
                + "(\(Format.bytes(current)) versus \(Format.bytes(typical)) typical)."
        }
    }
}

/// Learns what "normal" looks like for each program on this Mac, and flags departures.
///
/// Every comparable monitor shows current values and leaves the interpretation to you.
/// Knowing Chrome is using 2.1 GB is only useful if you know whether that is unusual *for
/// your machine*, which is what this answers.
///
/// Statistics are kept as an exponentially weighted mean and variance, so the baseline
/// tracks genuine long-term change (a program that gets heavier after an update) instead of
/// being anchored forever to the first day it was seen.
///
/// Honesty constraints, because a false "this is abnormal" is worse than silence:
/// - nothing is claimed until `minimumSamples` observations exist,
/// - a value must be both a large multiple of the mean **and** a genuine statistical
///   outlier, so a program with naturally spiky usage does not trip it constantly,
/// - absolute floors stop trivia being flagged: 3× a baseline of 0.1% CPU is still nothing.
public final class BaselineStore {

    /// Weight of each new sample. Small, so a baseline is a long-run habit, not a mood.
    public static let smoothing = 0.02
    /// No claim is made below this many observations.
    public static let minimumSamples = 60
    /// Must be at least this many times the usual value.
    public static let ratioThreshold = 2.5
    /// And this many standard deviations out.
    public static let sigmaThreshold = 3.0
    /// Below these, a multiple of the baseline is not worth mentioning.
    public static let cpuFloorPercent = 5.0
    public static let memoryFloorBytes = 200_000_000.0

    private var baselines: [String: ProcessBaseline] = [:]
    private let storageURL: URL?
    private var isDirty = false

    /// - Parameter storageURL: where to persist. Pass nil for an in-memory store (tests).
    public init(storageURL: URL? = BaselineStore.defaultStorageURL()) {
        self.storageURL = storageURL
        load()
    }

    public static func defaultStorageURL() -> URL? {
        guard let support = FileManager.default.urls(
            for: .applicationSupportDirectory, in: .userDomainMask
        ).first else { return nil }
        let directory = support.appendingPathComponent("Spectra", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory.appendingPathComponent("baselines.json")
    }

    /// Identity for learning purposes.
    ///
    /// Deliberately not the pid, which changes on every launch. The bundle identifier is
    /// preferred, then the executable path; both survive restarts and updates.
    public static func key(for process: ProcessSnapshot) -> String {
        if let bundle = process.bundleIdentifier, !bundle.isEmpty { return bundle }
        if let path = process.executablePath, !path.isEmpty { return path }
        return process.shortName
    }

    public var count: Int { baselines.count }

    public func baseline(for key: String) -> ProcessBaseline? { baselines[key] }

    /// Folds one sampling pass into the learned statistics.
    public func observe(_ processes: [ProcessSnapshot], now: Date = Date()) {
        for process in processes {
            // A restricted process has no measurement, and must not be learned as zero.
            guard let cpu = process.cpuPercent.value,
                  let memory = process.memoryFootprint.value.map({ Double($0) })
            else { continue }

            let key = Self.key(for: process)
            var baseline = baselines[key] ?? ProcessBaseline(
                key: key, displayName: process.name,
                cpuMean: cpu, cpuVariance: 0,
                memoryMean: memory, memoryVariance: 0,
                sampleCount: 0, lastSeen: now
            )

            let alpha = Self.smoothing
            let cpuDelta = cpu - baseline.cpuMean
            baseline.cpuMean += alpha * cpuDelta
            baseline.cpuVariance = (1 - alpha) * (baseline.cpuVariance + alpha * cpuDelta * cpuDelta)

            let memoryDelta = memory - baseline.memoryMean
            baseline.memoryMean += alpha * memoryDelta
            baseline.memoryVariance =
                (1 - alpha) * (baseline.memoryVariance + alpha * memoryDelta * memoryDelta)

            baseline.sampleCount += 1
            baseline.lastSeen = now
            baseline.displayName = process.name
            baselines[key] = baseline
        }
        isDirty = true
    }

    /// Processes currently behaving unlike themselves.
    public func anomalies(in processes: [ProcessSnapshot]) -> [BaselineAnomaly] {
        var found: [BaselineAnomaly] = []

        for process in processes {
            let key = Self.key(for: process)
            guard let baseline = baselines[key],
                  baseline.sampleCount >= Self.minimumSamples
            else { continue }

            if let cpu = process.cpuPercent.value,
               let anomaly = check(
                   value: cpu, mean: baseline.cpuMean,
                   deviation: baseline.cpuStandardDeviation, floor: Self.cpuFloorPercent
               ) {
                found.append(
                    BaselineAnomaly(
                        id: "\(key)-cpu", processName: baseline.displayName, metric: .cpu,
                        current: anomaly, typical: baseline.cpuMean,
                        sampleCount: baseline.sampleCount
                    )
                )
            }

            if let memory = process.memoryFootprint.value.map({ Double($0) }),
               let anomaly = check(
                   value: memory, mean: baseline.memoryMean,
                   deviation: baseline.memoryStandardDeviation, floor: Self.memoryFloorBytes
               ) {
                found.append(
                    BaselineAnomaly(
                        id: "\(key)-memory", processName: baseline.displayName, metric: .memory,
                        current: anomaly, typical: baseline.memoryMean,
                        sampleCount: baseline.sampleCount
                    )
                )
            }
        }
        return found.sorted { $0.ratio > $1.ratio }
    }

    /// All three conditions must hold, which is what keeps this quiet in normal use.
    private func check(value: Double, mean: Double, deviation: Double, floor: Double) -> Double? {
        guard value >= floor else { return nil }
        guard mean > 0, value > mean * Self.ratioThreshold else { return nil }
        // A process with naturally wild usage has a large deviation and will not trip.
        guard deviation <= 0 || value > mean + Self.sigmaThreshold * deviation else { return nil }
        return value
    }

    // MARK: - Persistence

    /// Drops entries not seen for a long time so the file cannot grow without bound.
    public func prune(olderThan interval: TimeInterval = 60 * 60 * 24 * 30, now: Date = Date()) {
        let cutoff = now.addingTimeInterval(-interval)
        let before = baselines.count
        baselines = baselines.filter { $0.value.lastSeen >= cutoff }
        if baselines.count != before { isDirty = true }
    }

    public func save() {
        guard isDirty, let storageURL else { return }
        guard let data = try? JSONEncoder().encode(Array(baselines.values)) else { return }
        try? data.write(to: storageURL, options: .atomic)
        isDirty = false
    }

    private func load() {
        guard let storageURL, let data = try? Data(contentsOf: storageURL),
              let stored = try? JSONDecoder().decode([ProcessBaseline].self, from: data)
        else { return }
        baselines = Dictionary(uniqueKeysWithValues: stored.map { ($0.key, $0) })
    }

    public func removeAll() {
        baselines.removeAll()
        isDirty = true
        if let storageURL { try? FileManager.default.removeItem(at: storageURL) }
    }
}
