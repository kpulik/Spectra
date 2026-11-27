import XCTest
@testable import SpectraCore

/// The arithmetic behind every rate and percentage in the app. These are the numbers a
/// user would never be able to check by eye, so they are checked here instead.
final class RateTrackerTests: XCTestCase {

    private let t0 = Date(timeIntervalSince1970: 1_000_000)

    func testFirstSampleIsWarmingUpNotZero() {
        var tracker = RateTracker()
        // Reporting 0 B/s for a first sample is the exact failure AGENTS.md section 67
        // forbids: it is indistinguishable from genuinely idle.
        XCTAssertEqual(tracker.rate(for: 1000, at: t0).reason, .warmingUp)
    }

    func testRateIsDeltaOverElapsedTime() {
        var tracker = RateTracker()
        _ = tracker.rate(for: 1000, at: t0)
        let rate = tracker.rate(for: 3000, at: t0.addingTimeInterval(2))
        XCTAssertEqual(rate.value ?? 0, 1000, accuracy: 0.001)
    }

    func testCounterGoingBackwardsReseedsInsteadOfReportingNonsense() {
        var tracker = RateTracker()
        _ = tracker.rate(for: 5000, at: t0)
        // Device replaced or counter wrapped: must not produce a negative or huge rate.
        XCTAssertEqual(tracker.rate(for: 10, at: t0.addingTimeInterval(1)).reason, .warmingUp)
    }

    func testLongGapIsTreatedAsSleepAndDiscarded() {
        var tracker = RateTracker()
        _ = tracker.rate(for: 0, at: t0)
        // Three hours asleep, then a huge counter delta. Reporting it would draw a fake
        // spike (AGENTS.md section 86).
        let afterSleep = tracker.rate(for: 50_000_000_000, at: t0.addingTimeInterval(10_800))
        XCTAssertEqual(afterSleep.reason, .warmingUp)
    }

    func testTrackerRecoversAfterTheDiscardedInterval() {
        var tracker = RateTracker()
        _ = tracker.rate(for: 0, at: t0)
        _ = tracker.rate(for: 50_000, at: t0.addingTimeInterval(10_800))
        // The sample that reseeded must itself become the new baseline.
        let rate = tracker.rate(for: 51_000, at: t0.addingTimeInterval(10_801))
        XCTAssertEqual(rate.value ?? 0, 1000, accuracy: 0.001)
    }

    func testZeroElapsedTimeDoesNotDivideByZero() {
        var tracker = RateTracker()
        _ = tracker.rate(for: 100, at: t0)
        XCTAssertEqual(tracker.rate(for: 200, at: t0).reason, .warmingUp)
    }

    func testResetClearsBaseline() {
        var tracker = RateTracker()
        _ = tracker.rate(for: 100, at: t0)
        tracker.reset()
        XCTAssertEqual(tracker.rate(for: 200, at: t0.addingTimeInterval(1)).reason, .warmingUp)
    }
}

final class CPULoadTests: XCTestCase {

    func testTickDeltasNormaliseToFractionsSummingToOne() {
        // [user, system, idle, nice]
        let previous: [UInt32] = [100, 100, 800, 0]
        let current: [UInt32] = [200, 300, 1300, 0]  // deltas: 100, 200, 500, 0 -> 800
        let load = CPUCollector.load(from: previous, to: current)
        XCTAssertNotNil(load)
        XCTAssertEqual(load!.user, 0.125, accuracy: 0.0001)
        XCTAssertEqual(load!.system, 0.25, accuracy: 0.0001)
        XCTAssertEqual(load!.idle, 0.625, accuracy: 0.0001)
        XCTAssertEqual(load!.user + load!.system + load!.nice + load!.idle, 1.0, accuracy: 0.0001)
        XCTAssertEqual(load!.busy, 0.375, accuracy: 0.0001)
    }

    func testIdleMachineReportsFullyIdleNotBusy() {
        let load = CPUCollector.load(from: [10, 10, 10, 10], to: [10, 10, 1010, 10])
        XCTAssertEqual(load?.idle ?? 0, 1.0, accuracy: 0.0001)
        XCTAssertEqual(load?.busy ?? 1, 0.0, accuracy: 0.0001)
    }

    func testNoTickMovementYieldsNilRatherThanDivideByZero() {
        XCTAssertNil(CPUCollector.load(from: [5, 5, 5, 5], to: [5, 5, 5, 5]))
    }

    func testBackwardsTicksYieldNil() {
        // Counter reset: a naive subtraction would underflow into an enormous fraction.
        XCTAssertNil(CPUCollector.load(from: [500, 500, 500, 500], to: [1, 1, 1, 1]))
    }

    func testMalformedInputYieldsNil() {
        XCTAssertNil(CPUCollector.load(from: [1, 2], to: [3, 4]))
    }
}

final class RingBufferTests: XCTestCase {

    func testAppendingBeyondCapacityKeepsNewestInOrder() {
        var buffer = RingBuffer<Int>(capacity: 3)
        for value in 1...5 { buffer.append(value) }
        XCTAssertEqual(buffer.elements, [3, 4, 5])
        XCTAssertEqual(buffer.count, 3)
        XCTAssertEqual(buffer.last, 5)
    }

    func testPartiallyFilledBufferPreservesOrder() {
        var buffer = RingBuffer<Int>(capacity: 5)
        buffer.append(1)
        buffer.append(2)
        XCTAssertEqual(buffer.elements, [1, 2])
        XCTAssertEqual(buffer.last, 2)
    }

    func testExactlyFullBufferIsNotTreatedAsWrapped() {
        var buffer = RingBuffer<Int>(capacity: 3)
        for value in 1...3 { buffer.append(value) }
        XCTAssertEqual(buffer.elements, [1, 2, 3])
    }

    func testEmptyBufferIsSafe() {
        let buffer = RingBuffer<Int>(capacity: 4)
        XCTAssertTrue(buffer.isEmpty)
        XCTAssertNil(buffer.last)
        XCTAssertEqual(buffer.elements, [])
    }

    func testCapacityIsAlwaysAtLeastOne() {
        var buffer = RingBuffer<Int>(capacity: 0)
        buffer.append(7)
        XCTAssertEqual(buffer.elements, [7])
    }
}

final class MetricHistoryTests: XCTestCase {

    private let t0 = Date(timeIntervalSince1970: 2_000_000)

    func testMemoryStaysBoundedRegardlessOfSampleCount() {
        let history = MetricHistory(
            id: "cpu", fineCapacity: 10, coarseCapacity: 5, coarseBucketDuration: 1
        )
        for i in 0..<10_000 {
            history.record(Double(i), at: t0.addingTimeInterval(Double(i) * 0.1))
        }
        let points = history.points(over: 100_000, now: t0.addingTimeInterval(1000))
        // Bounded by fine + coarse capacity, not by how long the app has been running.
        XCTAssertLessThanOrEqual(points.count, 15)
        XCTAssertEqual(history.latest?.value, 9999)
    }

    func testNonFiniteValuesAreRejected() {
        let history = MetricHistory(id: "x")
        history.record(.nan, at: t0)
        history.record(.infinity, at: t0)
        XCTAssertTrue(history.isEmpty)
    }

    func testRemoveAllClearsHistory() {
        let history = MetricHistory(id: "x")
        history.record(1, at: t0)
        history.removeAll()
        XCTAssertTrue(history.isEmpty)
        XCTAssertNil(history.latest)
    }

    func testStoreIgnoresNilValues() {
        let store = TimeSeriesStore()
        store.record(.cpuTotal, nil, at: t0)
        XCTAssertNil(store.latest(.cpuTotal))
        store.record(.cpuTotal, 42, at: t0)
        XCTAssertEqual(store.latest(.cpuTotal), 42)
    }

    func testAggregateThroughputHistoryKeysRemainIndependent() {
        let store = TimeSeriesStore()
        store.record(.diskRead, 10, at: t0)
        store.record(.diskTotal, 15, at: t0)
        store.record(.networkIn, 20, at: t0)
        store.record(.networkTotal, 25, at: t0)

        XCTAssertEqual(store.latest(.diskRead), 10)
        XCTAssertEqual(store.latest(.diskTotal), 15)
        XCTAssertEqual(store.latest(.networkIn), 20)
        XCTAssertEqual(store.latest(.networkTotal), 25)
    }
}

final class SamplingRatesTests: XCTestCase {

    func testRatesAreClampedToASafeFloor() {
        let rates = SamplingRates(system: 0, processes: 0, history: 0).clamped()
        XCTAssertGreaterThanOrEqual(rates.system, 0.1)
        XCTAssertGreaterThanOrEqual(rates.processes, 0.25)
        XCTAssertGreaterThanOrEqual(rates.history, 1)
    }

    func testFastPresetsWarnAboutOverhead() {
        XCTAssertTrue(PollingPreset.ultraFast.warnsAboutOverhead)
        XCTAssertFalse(PollingPreset.normal.warnsAboutOverhead)
    }
}
