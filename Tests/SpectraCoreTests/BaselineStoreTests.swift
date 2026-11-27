import XCTest
@testable import SpectraCore

/// A false "this is abnormal" is worse than silence, so most of these tests are about the
/// store staying quiet rather than about it firing.
final class BaselineStoreTests: XCTestCase {

    private func store() -> BaselineStore {
        // nil storage keeps the test off disk and out of the user's real baselines.
        BaselineStore(storageURL: nil)
    }

    private func process(
        _ name: String, cpu: Double?, memory: UInt64?, bundle: String? = nil
    ) -> ProcessSnapshot {
        makeProcess(
            name: name,
            bundleIdentifier: bundle ?? "com.test.\(name)",
            applicationName: name,
            cpuPercent: cpu.map { .available($0) } ?? .unavailable(.permissionDenied),
            memoryFootprint: memory.map { .available($0) } ?? .unavailable(.permissionDenied)
        )
    }

    private func train(
        _ store: BaselineStore, _ name: String, cpu: Double, memory: UInt64, samples: Int
    ) {
        for _ in 0..<samples {
            store.observe([process(name, cpu: cpu, memory: memory)])
        }
    }

    func testNothingIsClaimedBeforeEnoughSamples() {
        let store = store()
        // Well under the minimum, and wildly above the mean.
        train(store, "app", cpu: 10, memory: 500_000_000, samples: 10)
        let spike = [process("app", cpu: 400, memory: 8_000_000_000)]
        XCTAssertTrue(store.anomalies(in: spike).isEmpty)
    }

    func testSustainedNormalUseProducesNoAnomalies() {
        let store = store()
        train(store, "app", cpu: 20, memory: 1_000_000_000, samples: 200)
        let normal = [process("app", cpu: 21, memory: 1_010_000_000)]
        XCTAssertTrue(store.anomalies(in: normal).isEmpty)
    }

    func testLargeDepartureIsFlaggedOnceLearned() {
        let store = store()
        train(store, "app", cpu: 10, memory: 500_000_000, samples: 200)
        let spike = [process("app", cpu: 200, memory: 6_000_000_000)]
        let anomalies = store.anomalies(in: spike)

        XCTAssertEqual(Set(anomalies.map(\.metric)), [.cpu, .memory])
        let memoryAnomaly = anomalies.first { $0.metric == .memory }
        XCTAssertGreaterThan(memoryAnomaly?.ratio ?? 0, 5)
        XCTAssertTrue(memoryAnomaly?.description.contains("×") ?? false)
    }

    func testTrivialValuesAreNotFlaggedEvenAtHugeMultiples() {
        let store = store()
        // 0.1% CPU baseline; 3% is 30x the mean but still nothing worth saying.
        train(store, "idle", cpu: 0.1, memory: 10_000_000, samples: 200)
        let anomalies = store.anomalies(in: [process("idle", cpu: 3, memory: 30_000_000)])
        XCTAssertTrue(anomalies.isEmpty, "flagged a trivial absolute value")
    }

    func testNaturallySpikyProcessesDoNotTripConstantly() {
        let store = store()
        // Alternating heavy and idle gives a large standard deviation.
        for i in 0..<300 {
            let cpu: Double = i % 2 == 0 ? 5 : 195
            store.observe([process("spiky", cpu: cpu, memory: 1_000_000_000)])
        }
        // A value within its normal swing must not be called unusual.
        let anomalies = store.anomalies(in: [process("spiky", cpu: 195, memory: 1_000_000_000)])
        XCTAssertTrue(
            anomalies.filter { $0.metric == .cpu }.isEmpty,
            "a process with naturally wild usage was flagged"
        )
    }

    func testRestrictedProcessesAreNeverLearnedAsZero() {
        let store = store()
        for _ in 0..<100 {
            store.observe([process("restricted", cpu: nil, memory: nil)])
        }
        // Nothing measurable was seen, so nothing should have been recorded.
        XCTAssertEqual(store.count, 0)
    }

    func testBaselineIsKeyedOnIdentityThatSurvivesRestarts() {
        // The pid changes every launch, so it must not be part of the key.
        let first = makeProcess(pid: 100, name: "app", bundleIdentifier: "com.test.app")
        let second = makeProcess(pid: 999, name: "app", bundleIdentifier: "com.test.app")
        XCTAssertEqual(BaselineStore.key(for: first), BaselineStore.key(for: second))
    }

    func testKeyFallsBackWhenThereIsNoBundleIdentifier() {
        let process = makeProcess(
            name: "daemon", executablePath: "/usr/libexec/daemon", bundleIdentifier: nil
        )
        XCTAssertEqual(BaselineStore.key(for: process), "/usr/libexec/daemon")
    }

    func testBaselineAdaptsToGenuineLongTermChange() {
        let store = store()
        train(store, "app", cpu: 10, memory: 500_000_000, samples: 200)
        let before = store.baseline(for: "com.test.app")?.cpuMean ?? 0
        // The program legitimately gets heavier and stays there.
        train(store, "app", cpu: 40, memory: 500_000_000, samples: 400)
        let after = store.baseline(for: "com.test.app")?.cpuMean ?? 0
        XCTAssertGreaterThan(after, before * 2, "baseline did not adapt to sustained change")
    }

    func testPruneDropsStaleEntries() {
        let store = store()
        let old = Date().addingTimeInterval(-60 * 60 * 24 * 90)
        store.observe([process("ancient", cpu: 5, memory: 100_000_000)], now: old)
        XCTAssertEqual(store.count, 1)
        store.prune()
        XCTAssertEqual(store.count, 0)
    }

    func testRemoveAllClearsLearning() {
        let store = store()
        train(store, "app", cpu: 10, memory: 500_000_000, samples: 100)
        store.removeAll()
        XCTAssertEqual(store.count, 0)
    }

    func testPersistenceRoundTrips() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("spectra-baseline-test-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }

        let first = BaselineStore(storageURL: url)
        for _ in 0..<120 {
            first.observe([process("app", cpu: 12, memory: 800_000_000)])
        }
        first.save()

        let second = BaselineStore(storageURL: url)
        let baseline = second.baseline(for: "com.test.app")
        XCTAssertNotNil(baseline, "baselines did not survive a restart")
        XCTAssertEqual(baseline?.cpuMean ?? 0, 12, accuracy: 1.0)
        XCTAssertGreaterThanOrEqual(baseline?.sampleCount ?? 0, 120)
    }
}

final class BatteryHealthTests: XCTestCase {

    private func health(percent: Double?, cycles: Int, design: Int?) -> BatteryHealth {
        BatteryHealth(
            cycleCount: cycles, designCycleCount: design,
            healthPercent: percent.map { .available($0) }
                ?? .unavailable(.notSupported("none")),
            currentCapacityMAh: nil, designCapacityMAh: nil, voltage: nil,
            temperature: .unavailable(.notSupported("none")), isCharging: false
        )
    }

    func testConditionTracksCapacityAndCycles() {
        // Apple's service threshold is 80% of design capacity.
        XCTAssertEqual(health(percent: 98, cycles: 82, design: 1000).derivedCondition, "Normal")
        XCTAssertEqual(health(percent: 85, cycles: 82, design: 1000).derivedCondition, "Showing wear")
        XCTAssertEqual(health(percent: 75, cycles: 82, design: 1000).derivedCondition, "Service recommended")
        XCTAssertEqual(health(percent: 95, cycles: 1200, design: 1000).derivedCondition, "Service recommended")
    }

    func testUnknownCapacityDoesNotClaimAVerdict() {
        XCTAssertEqual(health(percent: nil, cycles: 50, design: 1000).derivedCondition, "Unknown")
    }

    func testCycleFractionIsBounded() {
        XCTAssertEqual(health(percent: 90, cycles: 500, design: 1000).cycleFraction ?? 0, 0.5, accuracy: 0.001)
        XCTAssertEqual(health(percent: 90, cycles: 5000, design: 1000).cycleFraction ?? 0, 1.0, accuracy: 0.001)
        XCTAssertNil(health(percent: 90, cycles: 50, design: nil).cycleFraction)
    }
}

final class WakeAssertionTests: XCTestCase {

    private func assertion(_ type: String) -> WakeAssertion {
        WakeAssertion(pid: 1, processName: "test", type: type, name: "reason")
    }

    func testSleepBlockingTypesAreDistinguishedFromActivityRecords() {
        XCTAssertTrue(assertion("PreventUserIdleSystemSleep").preventsSleep)
        XCTAssertTrue(assertion("NoIdleSleepAssertion").preventsSleep)
        XCTAssertTrue(assertion("PreventSystemSleep").preventsSleep)
        // UserIsActive merely records presence and must not be reported as blocking sleep.
        XCTAssertFalse(assertion("UserIsActive").preventsSleep)
    }

    func testEveryTypeExplainsItself() {
        for type in ["PreventUserIdleSystemSleep", "NoIdleSleepAssertion", "UserIsActive",
                     "PreventUserIdleDisplaySleep", "SomethingUnrecognised"] {
            XCTAssertFalse(assertion(type).explanation.isEmpty)
        }
    }

    func testLiveSystemReadReturnsPlausibleAssertions() {
        // Reads the real machine: every entry must at least be well-formed.
        for assertion in WakeAssertionCollector().sample() {
            XCTAssertGreaterThan(assertion.pid, 0)
            XCTAssertFalse(assertion.type.isEmpty)
            XCTAssertFalse(assertion.processName.isEmpty)
        }
    }
}
