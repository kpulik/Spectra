import Foundation

public struct TimeSeriesPoint: Sendable, Equatable {
    public let time: Date
    public let value: Double
    /// Peak within the bucket this point represents. Equal to `value` for fine points.
    public let peak: Double

    public init(time: Date, value: Double, peak: Double? = nil) {
        self.time = time
        self.value = value
        self.peak = peak ?? value
    }
}

/// Fixed-capacity circular buffer. Appending past capacity overwrites the oldest element
/// in O(1) with no allocation, which is what keeps live graphs from growing without bound
/// (AGENTS.md section 28).
public struct RingBuffer<Element: Sendable>: Sendable {
    private var storage: [Element]
    private var nextIndex = 0
    public private(set) var count = 0
    public let capacity: Int

    public init(capacity: Int) {
        self.capacity = Swift.max(1, capacity)
        storage = []
        storage.reserveCapacity(self.capacity)
    }

    public mutating func append(_ element: Element) {
        if storage.count < capacity {
            storage.append(element)
        } else {
            storage[nextIndex] = element
        }
        nextIndex = (nextIndex + 1) % capacity
        count = Swift.min(count + 1, capacity)
    }

    /// Oldest to newest.
    public var elements: [Element] {
        guard count == capacity else { return storage }
        // Buffer has wrapped: the oldest element sits at nextIndex.
        return Array(storage[nextIndex...] + storage[..<nextIndex])
    }

    public var last: Element? {
        guard !storage.isEmpty else { return nil }
        let index = (nextIndex - 1 + capacity) % capacity
        return index < storage.count ? storage[index] : storage.last
    }

    public var isEmpty: Bool { count == 0 }

    public mutating func removeAll() {
        storage.removeAll(keepingCapacity: true)
        nextIndex = 0
        count = 0
    }
}

/// One metric's history at two resolutions.
///
/// Live graphs need every sample; a 24-hour view does not. Keeping 24 hours at 500 ms
/// would be 172,800 points per metric. Instead recent samples stay at full rate in `fine`
/// and are folded into fixed-width buckets in `coarse`, so memory is bounded by capacity
/// rather than by how long the app has been running.
///
/// A reference type on purpose. As an observed `@Observable` value property, each of the
/// thirteen `record` calls per sample counted as a separate mutation and invalidated every
/// view reading history, so one sample triggered thirteen SwiftUI update passes. Reference
/// semantics keep recording out of the observation graph entirely; views redraw once per
/// sample when the snapshot itself changes. Main-actor confined, so not `Sendable`.
public final class MetricHistory {
    public let id: String
    private var fine: RingBuffer<TimeSeriesPoint>
    private var coarse: RingBuffer<TimeSeriesPoint>

    private let coarseBucketDuration: TimeInterval
    private var bucketStart: Date?
    private var bucketSum: Double = 0
    private var bucketPeak: Double = 0
    private var bucketCount: Int = 0

    /// - Parameters:
    ///   - fineCapacity: samples kept at full rate (default ~10 min at 1 Hz).
    ///   - coarseCapacity: buckets kept (default 24 h at 30 s buckets).
    public init(
        id: String,
        fineCapacity: Int = 600,
        coarseCapacity: Int = 2880,
        coarseBucketDuration: TimeInterval = 30
    ) {
        self.id = id
        self.fine = RingBuffer(capacity: fineCapacity)
        self.coarse = RingBuffer(capacity: coarseCapacity)
        self.coarseBucketDuration = coarseBucketDuration
    }

    public func record(_ value: Double, at time: Date) {
        guard value.isFinite else { return }
        fine.append(TimeSeriesPoint(time: time, value: value))

        if let start = bucketStart, time.timeIntervalSince(start) >= coarseBucketDuration {
            flushBucket(endingAt: start.addingTimeInterval(coarseBucketDuration))
            bucketStart = time
        } else if bucketStart == nil {
            bucketStart = time
        }
        bucketSum += value
        bucketPeak = Swift.max(bucketPeak, value)
        bucketCount += 1
    }

    private func flushBucket(endingAt time: Date) {
        guard bucketCount > 0 else { return }
        coarse.append(
            TimeSeriesPoint(time: time, value: bucketSum / Double(bucketCount), peak: bucketPeak)
        )
        bucketSum = 0
        bucketPeak = 0
        bucketCount = 0
    }

    /// Points covering the requested window, choosing the resolution that can serve it.
    public func points(over window: TimeInterval, now: Date = Date()) -> [TimeSeriesPoint] {
        let cutoff = now.addingTimeInterval(-window)
        let finePoints = fine.elements.filter { $0.time >= cutoff }
        // Use fine data when it actually spans the window, otherwise fall back to buckets.
        if let oldest = finePoints.first, oldest.time <= cutoff.addingTimeInterval(window * 0.1) {
            return finePoints
        }
        let coarsePoints = coarse.elements.filter { $0.time >= cutoff }
        return coarsePoints.isEmpty ? finePoints : coarsePoints + finePoints
    }

    public var latest: TimeSeriesPoint? { fine.last }
    public var isEmpty: Bool { fine.isEmpty }

    public func removeAll() {
        fine.removeAll()
        coarse.removeAll()
        bucketStart = nil
        bucketSum = 0
        bucketPeak = 0
        bucketCount = 0
    }
}

/// Named collection of metric histories. Reference type for the reason given on
/// `MetricHistory`.
public final class TimeSeriesStore {
    public enum Key: String, Sendable, CaseIterable {
        case cpuTotal, cpuUser, cpuSystem
        case memoryUsed, memoryPressure, swapUsed
        case gpuUtilisation
        case diskRead, diskWrite, diskTotal, diskReadOperations, diskWriteOperations
        case networkIn, networkOut, networkTotal, networkPacketsIn, networkPacketsOut
        case selfCPU, selfMemory
        case systemPower, cpuTemperature, gpuTemperature, fanSpeed
    }

    private var series: [Key: MetricHistory] = [:]

    public init() {
        for key in Key.allCases {
            series[key] = MetricHistory(id: key.rawValue)
        }
    }

    public func record(_ key: Key, _ value: Double?, at time: Date) {
        guard let value else { return }
        series[key]?.record(value, at: time)
    }

    public func points(_ key: Key, over window: TimeInterval, now: Date = Date()) -> [TimeSeriesPoint] {
        series[key]?.points(over: window, now: now) ?? []
    }

    public func latest(_ key: Key) -> Double? {
        series[key]?.latest?.value
    }

    public func removeAll() {
        for key in series.keys {
            series[key]?.removeAll()
        }
    }
}
