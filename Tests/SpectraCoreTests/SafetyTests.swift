import Darwin
import XCTest
@testable import SpectraCore

/// Builds a `ProcessSnapshot` with sensible defaults so each test can state only the
/// attributes it actually cares about.
func makeProcess(
    pid: pid_t = 4242,
    startTime: UInt64 = 1_700_000_000_000_000,
    name: String = "example",
    shortName: String? = nil,
    executablePath: String? = "/Applications/Example.app/Contents/MacOS/Example",
    bundleIdentifier: String? = "com.example.Example",
    applicationName: String? = "Example",
    parentPID: pid_t = 1,
    uid: uid_t = 501,
    state: ProcessState = .running,
    isApplication: Bool = true,
    cpuPercent: Availability<Double> = .available(1.5),
    memoryFootprint: Availability<UInt64> = .available(100_000_000)
) -> ProcessSnapshot {
    ProcessSnapshot(
        identity: ProcessIdentity(pid: pid, startTimeMicroseconds: startTime),
        name: name,
        shortName: shortName ?? name,
        executablePath: executablePath,
        bundleIdentifier: bundleIdentifier,
        applicationName: applicationName,
        parentPID: parentPID,
        uid: uid,
        userName: uid == 0 ? "root" : "tester",
        state: state,
        isApplication: isApplication,
        is64Bit: true,
        architecture: "Apple silicon",
        cpuPercent: cpuPercent,
        cpuTimeSeconds: .available(12),
        memoryFootprint: memoryFootprint,
        residentSize: .available(90_000_000),
        virtualSize: .available(400_000_000),
        threadCount: .available(8),
        diskBytesRead: .available(0),
        diskBytesWritten: .available(0),
        diskReadRate: .available(0),
        diskWriteRate: .available(0),
        idleWakeupsPerSecond: .available(0),
        contextSwitchesPerSecond: .available(0)
    )
}

final class ProcessIdentityTests: XCTestCase {

    func testSamePIDWithDifferentStartTimeIsADifferentProcess() {
        // This is the whole point of the identity type: the kernel recycles PIDs, so a
        // stale row must not match the new occupant (AGENTS.md section 31).
        let original = ProcessIdentity(pid: 500, startTimeMicroseconds: 1_000)
        let recycled = ProcessIdentity(pid: 500, startTimeMicroseconds: 2_000)
        XCTAssertNotEqual(original, recycled)
        XCTAssertNotEqual(original.hashValue, recycled.hashValue)
    }

    func testIdenticalIdentitiesMatch() {
        XCTAssertEqual(
            ProcessIdentity(pid: 7, startTimeMicroseconds: 42),
            ProcessIdentity(pid: 7, startTimeMicroseconds: 42)
        )
    }

    func testStartDateDerivesFromMicroseconds() {
        let identity = ProcessIdentity(pid: 1, startTimeMicroseconds: 1_700_000_000_000_000)
        XCTAssertEqual(identity.startDate.timeIntervalSince1970, 1_700_000_000, accuracy: 0.001)
    }

    func testProcessStateMapsBSDStatusCodes() {
        XCTAssertEqual(ProcessState(pStat: 2), .running)
        XCTAssertEqual(ProcessState(pStat: 3), .sleeping)
        XCTAssertEqual(ProcessState(pStat: 5), .zombie)
        XCTAssertEqual(ProcessState(pStat: 99), .unknown)
    }
}

final class SafetyClassifierTests: XCTestCase {

    private let classifier = SafetyClassifier()

    func testLaunchdIsCritical() {
        let assessment = classifier.assess(
            makeProcess(
                pid: 1, name: "launchd", executablePath: "/sbin/launchd",
                bundleIdentifier: nil, applicationName: nil, uid: 0, isApplication: false
            )
        )
        XCTAssertEqual(assessment.level, .criticalSystemProcess)
        XCTAssertEqual(assessment.confidence, .known)
    }

    func testKernelIsCritical() {
        let assessment = classifier.assess(
            makeProcess(
                pid: 0, name: "kernel_task", executablePath: nil,
                bundleIdentifier: nil, applicationName: nil, uid: 0, isApplication: false
            )
        )
        XCTAssertEqual(assessment.level, .criticalSystemProcess)
    }

    func testNameSpoofingFromAUserDirectoryIsNotTrusted() {
        // The core rule of AGENTS.md section 19: a classification must never rest on the
        // process name alone. A binary in Downloads calling itself WindowServer must come
        // back as unknown, not as a trusted system process.
        let assessment = classifier.assess(
            makeProcess(
                pid: 6000, name: "WindowServer",
                executablePath: "/Users/tester/Downloads/WindowServer",
                bundleIdentifier: nil, applicationName: nil, uid: 501, isApplication: false
            )
        )
        XCTAssertEqual(assessment.level, .unknown)
        XCTAssertEqual(assessment.confidence, .unknown)
        XCTAssertTrue(
            assessment.reasons.contains { $0.contains("does not run from a system location") }
        )
    }

    func testRealWindowServerFromSystemPathIsCritical() {
        let assessment = classifier.assess(
            makeProcess(
                pid: 300, name: "WindowServer",
                executablePath: "/System/Library/PrivateFrameworks/SkyLight.framework/WindowServer",
                bundleIdentifier: nil, applicationName: nil, uid: 0, isApplication: false
            )
        )
        XCTAssertEqual(assessment.level, .criticalSystemProcess)
    }

    func testUserApplicationIsSafeToClose() {
        let assessment = classifier.assess(makeProcess())
        XCTAssertEqual(assessment.level, .safeToClose)
        XCTAssertTrue(assessment.consequence.lowercased().contains("unsaved"))
    }

    func testApplicationHelperIsUsuallySafe() {
        let assessment = classifier.assess(
            makeProcess(
                name: "Example Helper",
                executablePath: "/Applications/Example.app/Contents/Frameworks/Example Helper.app/Contents/MacOS/Example Helper",
                bundleIdentifier: nil, applicationName: nil, isApplication: false
            )
        )
        XCTAssertEqual(assessment.level, .usuallySafe)
    }

    func testUnknownRootProcessOutsideSystemPathsGetsCaution() {
        let assessment = classifier.assess(
            makeProcess(
                name: "vendord", executablePath: "/Library/VendorTools/vendord",
                bundleIdentifier: nil, applicationName: nil, uid: 0, isApplication: false
            )
        )
        XCTAssertEqual(assessment.level, .useCaution)
        XCTAssertEqual(assessment.confidence, .unknown)
    }

    func testAppleSystemDaemonIsSystemProcess() {
        let assessment = classifier.assess(
            makeProcess(
                name: "somed", executablePath: "/usr/libexec/somed",
                bundleIdentifier: nil, applicationName: nil, uid: 0, isApplication: false
            )
        )
        XCTAssertEqual(assessment.level, .systemProcess)
        XCTAssertTrue(assessment.restartsAutomatically)
    }

    func testSelfIsRecognised() {
        let assessment = classifier.assess(makeProcess(name: "Spectra"), isSelf: true)
        XCTAssertTrue(assessment.reasons.contains { $0.contains("Spectra") })
    }

    func testUnknownProcessesRequireStrongConfirmation() {
        XCTAssertTrue(SafetyLevel.unknown.requiresStrongConfirmation)
        XCTAssertTrue(SafetyLevel.criticalSystemProcess.requiresStrongConfirmation)
        XCTAssertFalse(SafetyLevel.safeToClose.requiresStrongConfirmation)
    }
}

final class ExplanationDatabaseTests: XCTestCase {

    private let database = ExplanationDatabase()

    func testDocumentedDaemonHasKnownConfidence() {
        let explanation = database.explanation(
            for: makeProcess(
                pid: 1, name: "launchd", executablePath: "/sbin/launchd",
                bundleIdentifier: nil, applicationName: nil, uid: 0, isApplication: false
            )
        )
        XCTAssertEqual(explanation.confidence, .known)
        XCTAssertFalse(explanation.plainWhatItDoes.isEmpty)
    }

    func testUnrecognisedSystemBinaryAdmitsItDoesNotKnow() {
        // AGENTS.md section 70: never invent a description for an undocumented daemon.
        let explanation = database.explanation(
            for: makeProcess(
                name: "zzunknownd", executablePath: "/usr/libexec/zzunknownd",
                bundleIdentifier: nil, applicationName: nil, uid: 0, isApplication: false
            )
        )
        XCTAssertEqual(explanation.confidence, .unknown)
        XCTAssertTrue(explanation.plainWhatItDoes.contains("could not"))
    }

    func testApplicationFallbackDescribesStructureNotInvention() {
        let explanation = database.explanation(for: makeProcess(name: "Example"))
        XCTAssertEqual(explanation.confidence, .likely)
        XCTAssertEqual(explanation.title, "Example")
    }
}

final class ProcessSignalTests: XCTestCase {

    func testDangerousSignalsAreFlagged() {
        XCTAssertTrue(ProcessSignal.kill.isDangerous)
        XCTAssertTrue(ProcessSignal.stop.isDangerous)
        XCTAssertFalse(ProcessSignal.terminate.isDangerous)
    }

    func testOnlyTermAndKillAreBasic() {
        XCTAssertEqual(ProcessSignal.allCases.filter(\.isBasic), [.terminate, .kill])
    }

    func testSignalRawValuesMatchUnix() {
        XCTAssertEqual(ProcessSignal.terminate.rawValue, SIGTERM)
        XCTAssertEqual(ProcessSignal.kill.rawValue, SIGKILL)
        XCTAssertEqual(ProcessSignal.stop.rawValue, SIGSTOP)
        XCTAssertEqual(ProcessSignal.cont.rawValue, SIGCONT)
    }
}

final class ProcessControlSafetyTests: XCTestCase {

    private let control = ProcessControl()

    func testDisposableProcessRejectsStaleIdentityThenAcceptsQuit() throws {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/sleep")
        child.arguments = ["60"]
        try child.run()
        defer {
            if child.isRunning { child.terminate() }
            child.waitUntilExit()
        }

        let process = try XCTUnwrap(KernProc.one(pid: child.processIdentifier))
        let identity = KernProc.identity(of: process)
        let stale = ProcessIdentity(
            pid: identity.pid, startTimeMicroseconds: identity.startTimeMicroseconds + 1
        )
        guard case .refusedIdentityChanged = control.send(.terminate, to: stale) else {
            return XCTFail("A stale identity must not receive a signal")
        }
        XCTAssertTrue(child.isRunning)
        XCTAssertEqual(control.send(.terminate, to: identity), .succeeded)
        child.waitUntilExit()
        XCTAssertTrue(control.hasExited(identity))
        XCTAssertEqual(control.send(.terminate, to: identity), .refusedProcessGone)
    }

    func testLivePIDOneRevalidatesAgainstTheRealKernel() {
        guard let launchd = KernProc.one(pid: 1) else {
            return XCTFail("could not read pid 1 from the kernel")
        }
        XCTAssertEqual(control.revalidate(KernProc.identity(of: launchd)), .unchanged)
    }

    func testMismatchedStartTimeIsReportedAsPIDReuse() {
        guard let launchd = KernProc.one(pid: 1) else {
            return XCTFail("could not read pid 1 from the kernel")
        }
        let real = KernProc.identity(of: launchd)
        let impostor = ProcessIdentity(
            pid: real.pid, startTimeMicroseconds: real.startTimeMicroseconds + 1
        )
        guard case .identityChanged = control.revalidate(impostor) else {
            return XCTFail("PID reuse was not detected")
        }
    }

    func testDeadPIDIsReportedAsGone() {
        let bogus = ProcessIdentity(pid: 999_999, startTimeMicroseconds: 1)
        XCTAssertEqual(control.revalidate(bogus), .gone)
    }

    func testSendingToAStaleIdentityRefusesRatherThanSignalling() {
        // The safety-critical path: a stale row must never reach kill(2).
        let stale = ProcessIdentity(pid: 1, startTimeMicroseconds: 1)
        let outcome = control.send(.terminate, to: stale)
        guard case .refusedIdentityChanged = outcome else {
            return XCTFail("expected refusal, got \(outcome)")
        }
    }

    func testSendingToADeadPIDRefuses() {
        let dead = ProcessIdentity(pid: 999_999, startTimeMicroseconds: 1)
        XCTAssertEqual(control.send(.terminate, to: dead), .refusedProcessGone)
    }

    func testSendingToSpectraItselfRefuses() {
        let selfIdentity = ProcessIdentity(pid: getpid(), startTimeMicroseconds: 0)
        XCTAssertEqual(control.send(.terminate, to: selfIdentity), .refusedSelf)
    }

    func testSpectraRecognisesItself() {
        XCTAssertTrue(control.isSelf(ProcessIdentity(pid: getpid(), startTimeMicroseconds: 0)))
    }
}
