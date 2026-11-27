import Darwin
import XCTest
@testable import SpectraCore

private func makeSystem(
    at date: Date, cpuBusy: Double = 0.2, usedFraction: Double = 0.5,
    pressure: MemoryPressureLevel = .normal, thermal: ThermalSample.State = .nominal
) -> SystemSnapshot {
    let total: UInt64 = 16_000_000_000
    let used = UInt64(Double(total) * usedFraction)
    return SystemSnapshot(
        timestamp: date,
        cpu: .available(
            CPUSample(
                total: CPULoad(user: cpuBusy, system: 0, nice: 0, idle: 1 - cpuBusy),
                perCore: [], interval: 1, loadAverage: nil
            )
        ),
        memory: MemorySample(
            total: total, free: 0, active: 0, inactive: 0, speculative: 0,
            wired: 0, compressed: 0, appMemory: used, cachedFiles: 0, used: used,
            pressureLevel: .available(pressure), freePercentage: .available(50),
            pageIns: 0, pageOuts: 0, swapIns: 0, swapOuts: 0,
            compressions: 0, decompressions: 0,
            swapInRate: .available(0), swapOutRate: .available(0)
        ),
        swap: .unavailable(.warmingUp),
        gpu: .unavailable(.warmingUp),
        disk: .unavailable(.warmingUp),
        network: .unavailable(.warmingUp),
        thermal: ThermalSample(state: thermal, lowPowerMode: false),
        power: .unavailable(.warmingUp)
    )
}

private func makeRecord(
    _ name: String, at date: Date, processes: [ProcessSnapshot],
    cpuBusy: Double = 0.2, usedFraction: Double = 0.5
) -> SystemSnapshotRecord {
    SystemSnapshotRecord(
        name: name, capturedAt: date,
        system: makeSystem(at: date, cpuBusy: cpuBusy, usedFraction: usedFraction),
        processes: ProcessSnapshotSet(
            timestamp: date, processes: processes, restrictedCount: 0, collectionDuration: 0.01
        )
    )
}

final class SnapshotComparisonTests: XCTestCase {

    private let t0 = Date(timeIntervalSince1970: 5_000_000)

    func testDetectsStartedAndExitedProcesses() {
        let before = makeRecord("A", at: t0, processes: [
            makeProcess(pid: 1, startTime: 1, name: "stays"),
            makeProcess(pid: 2, startTime: 2, name: "goes"),
        ])
        let after = makeRecord("B", at: t0.addingTimeInterval(60), processes: [
            makeProcess(pid: 1, startTime: 1, name: "stays"),
            makeProcess(pid: 3, startTime: 3, name: "new"),
        ])
        let diff = SnapshotComparison(before: before, after: after)
        XCTAssertEqual(diff.started.map(\.name), ["new"])
        XCTAssertEqual(diff.exited.map(\.name), ["goes"])
    }

    func testRestartedProcessIsAnExitAndALaunchNotAChange() {
        // Same pid, different start time: matching on pid alone would report this as one
        // process whose usage mysteriously changed.
        let before = makeRecord("A", at: t0, processes: [
            makeProcess(pid: 42, startTime: 100, name: "server", cpuPercent: .available(5))
        ])
        let after = makeRecord("B", at: t0.addingTimeInterval(60), processes: [
            makeProcess(pid: 42, startTime: 999, name: "server", cpuPercent: .available(90))
        ])
        let diff = SnapshotComparison(before: before, after: after)
        XCTAssertEqual(diff.started.count, 1)
        XCTAssertEqual(diff.exited.count, 1)
        XCTAssertTrue(diff.changed.isEmpty, "a restart was reported as a usage change")
    }

    func testRanksProcessesByHowMuchTheyMoved() {
        let before = makeRecord("A", at: t0, processes: [
            makeProcess(pid: 1, startTime: 1, name: "small", cpuPercent: .available(1),
                        memoryFootprint: .available(100_000_000)),
            makeProcess(pid: 2, startTime: 2, name: "big", cpuPercent: .available(1),
                        memoryFootprint: .available(100_000_000)),
        ])
        let after = makeRecord("B", at: t0.addingTimeInterval(60), processes: [
            makeProcess(pid: 1, startTime: 1, name: "small", cpuPercent: .available(3),
                        memoryFootprint: .available(120_000_000)),
            makeProcess(pid: 2, startTime: 2, name: "big", cpuPercent: .available(60),
                        memoryFootprint: .available(4_000_000_000)),
        ])
        let diff = SnapshotComparison(before: before, after: after)
        XCTAssertEqual(diff.changed.first?.name, "big")
        XCTAssertEqual(diff.changed.first?.cpuChange ?? 0, 59, accuracy: 0.001)
    }

    func testRestrictedProcessesYieldNoFabricatedChange() {
        let before = makeRecord("A", at: t0, processes: [
            makeProcess(pid: 1, startTime: 1, name: "root",
                        cpuPercent: .unavailable(.permissionDenied),
                        memoryFootprint: .unavailable(.permissionDenied))
        ])
        let after = makeRecord("B", at: t0.addingTimeInterval(60), processes: [
            makeProcess(pid: 1, startTime: 1, name: "root",
                        cpuPercent: .unavailable(.permissionDenied),
                        memoryFootprint: .unavailable(.permissionDenied))
        ])
        let diff = SnapshotComparison(before: before, after: after)
        XCTAssertTrue(diff.changed.isEmpty)
    }

    func testSystemDeltasAreSignedAndFormatted() {
        let before = makeRecord("A", at: t0, processes: [], cpuBusy: 0.2, usedFraction: 0.4)
        let after = makeRecord("B", at: t0.addingTimeInterval(60), processes: [],
                           cpuBusy: 0.7, usedFraction: 0.8)
        let diff = SnapshotComparison(before: before, after: after)
        let cpu = diff.systemDeltas.first { $0.id == "cpu" }
        XCTAssertNotNil(cpu)
        XCTAssertGreaterThan(cpu?.change ?? 0, 0)
        XCTAssertTrue(cpu?.formattedChange?.hasPrefix("+") ?? false)
        XCTAssertEqual(diff.elapsed, 60, accuracy: 0.001)
    }

    func testStateTransitionsAppearOnlyWhenTheyChange() {
        let same = SnapshotComparison(
            before: makeRecord("A", at: t0, processes: []),
            after: makeRecord("B", at: t0.addingTimeInterval(10), processes: [])
        )
        XCTAssertNil(same.systemDeltas.first { $0.id == "pressure" })

        let changedRecord = SystemSnapshotRecord(
            name: "C", capturedAt: t0.addingTimeInterval(10),
            system: makeSystem(at: t0.addingTimeInterval(10), pressure: .critical),
            processes: .empty
        )
        let changed = SnapshotComparison(
            before: makeRecord("A", at: t0, processes: []), after: changedRecord
        )
        XCTAssertNotNil(changed.systemDeltas.first { $0.id == "pressure" })
    }

    func testRedactedSystemExportDoesNotIncludeMachineBranding() {
        let output = Exporter.system(makeSystem(at: t0), privacy: .redacted)
        XCTAssertTrue(output.contains("Machine: redacted"))
    }
}

final class TimelineRecorderTests: XCTestCase {

    private let t0 = Date(timeIntervalSince1970: 6_000_000)

    func testOnlyTransitionsAreRecordedNotEverySample() {
        let recorder = TimelineRecorder()
        // Ten identical samples must not produce ten entries.
        for i in 0..<10 {
            recorder.observe(
                system: makeSystem(at: t0.addingTimeInterval(Double(i)), pressure: .normal),
                processes: nil
            )
        }
        XCTAssertTrue(recorder.recorded.isEmpty, "steady state produced events")
    }

    func testPressureTransitionIsRecordedWithSeverity() {
        let recorder = TimelineRecorder()
        recorder.observe(system: makeSystem(at: t0, pressure: .normal), processes: nil)
        let events = recorder.observe(
            system: makeSystem(at: t0.addingTimeInterval(1), pressure: .critical), processes: nil
        )
        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(events.first?.kind, .memoryPressure)
        XCTAssertEqual(events.first?.severity, .serious)
    }

    func testThermalTransitionIsRecorded() {
        let recorder = TimelineRecorder()
        recorder.observe(system: makeSystem(at: t0, thermal: .nominal), processes: nil)
        let events = recorder.observe(
            system: makeSystem(at: t0.addingTimeInterval(1), thermal: .serious), processes: nil
        )
        XCTAssertEqual(events.first?.kind, .thermal)
    }

    func testCPUSaturationIsRecordedOnEntryAndExitOnly() {
        let recorder = TimelineRecorder()
        recorder.observe(system: makeSystem(at: t0, cpuBusy: 0.2), processes: nil)
        // Enter saturation.
        XCTAssertEqual(
            recorder.observe(system: makeSystem(at: t0.addingTimeInterval(1), cpuBusy: 0.95),
                             processes: nil).count, 1)
        // Staying saturated must not keep firing.
        XCTAssertTrue(
            recorder.observe(system: makeSystem(at: t0.addingTimeInterval(2), cpuBusy: 0.97),
                             processes: nil).isEmpty)
        // Leaving saturation records once.
        XCTAssertEqual(
            recorder.observe(system: makeSystem(at: t0.addingTimeInterval(3), cpuBusy: 0.3),
                             processes: nil).count, 1)
    }

    func testCPUSaturationCapturesContemporaneousProcessEvidence() {
        let recorder = TimelineRecorder()
        let processes = ProcessSnapshotSet(
            timestamp: t0.addingTimeInterval(1),
            processes: [
                makeProcess(pid: 1, startTime: 1, name: "busy", cpuPercent: .available(80)),
                makeProcess(pid: 2, startTime: 2, name: "less busy", cpuPercent: .available(30)),
            ], restrictedCount: 0, collectionDuration: 0
        )
        recorder.observe(system: makeSystem(at: t0, cpuBusy: 0.2), processes: processes)
        let event = recorder.observe(
            system: makeSystem(at: t0.addingTimeInterval(1), cpuBusy: 0.95), processes: processes
        ).first
        XCTAssertEqual(event?.relatedProcesses.map(\.name), ["busy", "less busy"])
        XCTAssertEqual(event?.relatedProcesses.first?.cpuPercent, 80)
    }

    func testWakeIsRecordedAndResetsTransitionState() {
        let recorder = TimelineRecorder()
        recorder.observe(system: makeSystem(at: t0, pressure: .normal), processes: nil)
        recorder.recordWake(at: t0.addingTimeInterval(1))
        let events = recorder.observe(
            system: makeSystem(at: t0.addingTimeInterval(2), pressure: .critical), processes: nil
        )
        XCTAssertTrue(events.isEmpty, "post-wake baseline produced a false transition")
        XCTAssertEqual(recorder.recorded.first?.kind, .wake)
    }

    func testInvestigationKeepsOnlyNearbyEventsInChronologicalOrder() {
        let selected = TimelineEvent(date: t0, kind: .alert, title: "selected")
        let before = TimelineEvent(date: t0.addingTimeInterval(-30), kind: .thermal, title: "before")
        let tooEarly = TimelineEvent(date: t0.addingTimeInterval(-91), kind: .thermal, title: "too early")
        let after = TimelineEvent(date: t0.addingTimeInterval(20), kind: .alert, title: "after")
        let tooLate = TimelineEvent(date: t0.addingTimeInterval(31), kind: .alert, title: "too late")
        let investigation = TimelineInvestigation(
            event: selected, events: [after, tooEarly, selected, tooLate, before]
        )
        XCTAssertEqual(investigation.preceding.map(\.title), ["before"])
        XCTAssertEqual(investigation.following.map(\.title), ["after"])
    }

    func testFirstProcessSampleDoesNotReportEveryProcessAsNew() {
        let recorder = TimelineRecorder()
        let set = ProcessSnapshotSet(
            timestamp: t0,
            processes: (1...50).map { makeProcess(pid: pid_t($0), startTime: UInt64($0), name: "p\($0)") },
            restrictedCount: 0, collectionDuration: 0
        )
        let events = recorder.observe(system: makeSystem(at: t0), processes: set)
        XCTAssertTrue(
            events.filter { $0.kind == .processStarted }.isEmpty,
            "the initial population was reported as launches"
        )
    }

    func testTrivialHelpersDoNotFloodTheTimeline() {
        let recorder = TimelineRecorder()
        let base = ProcessSnapshotSet(
            timestamp: t0, processes: [makeProcess(pid: 1, startTime: 1, name: "existing")],
            restrictedCount: 0, collectionDuration: 0
        )
        recorder.observe(system: makeSystem(at: t0), processes: base)

        // A tiny non-application helper is not worth an entry.
        let withHelper = ProcessSnapshotSet(
            timestamp: t0.addingTimeInterval(1),
            processes: base.processes + [
                makeProcess(pid: 99, startTime: 99, name: "tiny", isApplication: false,
                            cpuPercent: .available(0.1), memoryFootprint: .available(5_000_000))
            ],
            restrictedCount: 0, collectionDuration: 0
        )
        let events = recorder.observe(
            system: makeSystem(at: t0.addingTimeInterval(1)), processes: withHelper
        )
        XCTAssertTrue(events.filter { $0.kind == .processStarted }.isEmpty)
    }

    func testCapacityIsBounded() {
        let recorder = TimelineRecorder(capacity: 5)
        for i in 0..<50 {
            recorder.record(
                TimelineEvent(date: t0.addingTimeInterval(Double(i)), kind: .alert, title: "e\(i)")
            )
        }
        XCTAssertEqual(recorder.recorded.count, 5)
        // Newest first.
        XCTAssertEqual(recorder.recorded.first?.title, "e49")
    }
}

final class ProcessRulesTests: XCTestCase {

    private let app = makeProcess(name: "app", bundleIdentifier: "com.test.app")
    private let other = makeProcess(pid: 77, name: "other", bundleIdentifier: "com.test.other")

    func testFavouritesAndIgnoresAreMutuallyExclusive() {
        var rules = ProcessRules()
        rules.toggleFavourite(app)
        XCTAssertTrue(rules.isFavourite(app))

        rules.toggleIgnored(app)
        XCTAssertTrue(rules.isIgnored(app))
        XCTAssertFalse(rules.isFavourite(app), "a process was both pinned and hidden")
    }

    func testRulesSurvivePIDChanges() {
        var rules = ProcessRules()
        rules.toggleFavourite(makeProcess(pid: 1, name: "app", bundleIdentifier: "com.test.app"))
        // Same program, new launch.
        let relaunched = makeProcess(pid: 5000, startTime: 999, name: "app",
                                     bundleIdentifier: "com.test.app")
        XCTAssertTrue(rules.isFavourite(relaunched))
    }

    func testApplyPinsFavouritesAndHidesIgnored() {
        var rules = ProcessRules()
        rules.toggleFavourite(other)
        rules.toggleIgnored(app)

        let result = rules.apply(to: [app, other], showIgnored: false)
        XCTAssertEqual(result.map(\.name), ["other"])

        let withHidden = rules.apply(to: [app, other], showIgnored: true)
        XCTAssertEqual(withHidden.first?.name, "other", "favourite was not pinned first")
        XCTAssertEqual(withHidden.count, 2)
    }

    func testNoRulesLeavesOrderUntouched() {
        let rules = ProcessRules()
        XCTAssertEqual(rules.apply(to: [app, other], showIgnored: false).map(\.name),
                       ["app", "other"])
    }
}

final class DiagnosticActionTests: XCTestCase {

    func testOnlyTheSafeActionIsRunnableDirectly() {
        // Anything needing admin rights is handed over as a command instead.
        XCTAssertTrue(DiagnosticAction.sampleProcess.isRunnable)
        XCTAssertFalse(DiagnosticAction.spindump.isRunnable)
        XCTAssertFalse(DiagnosticAction.systemDiagnostics.isRunnable)
    }

    func testEveryActionExplainsItselfBeforeRunning() {
        for action in DiagnosticAction.allCases {
            XCTAssertGreaterThan(action.explanation.count, 80, "\(action) lacks an explanation")
        }
    }

    func testCommandsAreProvidedForManualActions() {
        let runner = DiagnosticRunner()
        XCTAssertTrue(runner.command(for: .spindump, pid: 42)?.contains("sudo") ?? false)
        XCTAssertTrue(runner.command(for: .systemDiagnostics, pid: nil)?.contains("sysdiagnose") ?? false)
        XCTAssertTrue(runner.command(for: .sampleProcess, pid: 42)?.contains("sample 42") ?? false)
    }

    func testSamplingOurOwnProcessSucceeds() {
        let result = DiagnosticRunner().sampleProcess(pid: getpid(), duration: 1)
        XCTAssertTrue(result.succeeded, "could not sample our own process: \(result.output)")
        XCTAssertTrue(result.output.contains("Analysis of sampling"))
        XCTAssertNotNil(result.savedTo)
        if let url = result.savedTo { try? FileManager.default.removeItem(at: url) }
    }
}
