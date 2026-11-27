import Darwin
import XCTest
@testable import SpectraCore

final class ProcessQueryTests: XCTestCase {

    private let chrome = makeProcess(
        pid: 4481, name: "Google Chrome Helper (Renderer)",
        executablePath: "/Applications/Google Chrome.app/Contents/Frameworks/Google Chrome Helper (Renderer).app/Contents/MacOS/Google Chrome Helper (Renderer)",
        bundleIdentifier: "com.google.Chrome.helper.renderer",
        applicationName: "Google Chrome Helper (Renderer)",
        uid: 501,
        cpuPercent: .available(7.8),
        memoryFootprint: .available(3_400_000_000)
    )

    private let rootDaemon = makeProcess(
        pid: 120, name: "configd", executablePath: "/usr/libexec/configd",
        bundleIdentifier: nil, applicationName: nil, uid: 0,
        state: .sleeping, isApplication: false,
        cpuPercent: .unavailable(.permissionDenied),
        memoryFootprint: .unavailable(.permissionDenied)
    )

    func testEmptyQueryMatchesNothingByConstruction() {
        XCTAssertTrue(ProcessQuery("").isEmpty)
        XCTAssertTrue(ProcessQuery("   ").isEmpty)
    }

    func testPlainTextSearchesEveryIdentifyingField() {
        XCTAssertTrue(ProcessQuery("chrome").matches(chrome))
        XCTAssertTrue(ProcessQuery("4481").matches(chrome))
        XCTAssertTrue(ProcessQuery("com.google").matches(chrome))
        XCTAssertTrue(ProcessQuery("applications").matches(chrome))
        XCTAssertFalse(ProcessQuery("safari").matches(chrome))
    }

    func testTextSearchIsCaseInsensitive() {
        XCTAssertTrue(ProcessQuery("CHROME").matches(chrome))
        XCTAssertTrue(ProcessQuery("ChRoMe").matches(chrome))
    }

    func testNumericComparisons() {
        XCTAssertTrue(ProcessQuery("cpu > 5").matches(chrome))
        XCTAssertFalse(ProcessQuery("cpu > 50").matches(chrome))
        XCTAssertTrue(ProcessQuery("cpu < 10").matches(chrome))
        XCTAssertTrue(ProcessQuery("pid = 4481").matches(chrome))
    }

    func testMemoryComparisonParsesUnitSuffixes() {
        XCTAssertTrue(ProcessQuery("memory > 1GB").matches(chrome))
        XCTAssertTrue(ProcessQuery("memory > 1 GB").matches(chrome))
        XCTAssertFalse(ProcessQuery("memory > 10GB").matches(chrome))
        XCTAssertEqual(ProcessQuery.parseBytes("1GB"), 1_000_000_000)
        XCTAssertEqual(ProcessQuery.parseBytes("1GiB"), 1_073_741_824)
        XCTAssertEqual(ProcessQuery.parseBytes("512mb"), 512_000_000)
        XCTAssertEqual(ProcessQuery.parseBytes("2048"), 2048)
        XCTAssertNil(ProcessQuery.parseBytes("banana"))
    }

    /// Regression test for a bug that silently corrupted every memory ranking.
    ///
    /// `optionalUInt64.map(Double.init)` resolves to `Double.init(bitPattern:)`, not a
    /// numeric conversion, so a 3.4 GB footprint became 1.68e-314. Nothing crashed and
    /// every displayed byte figure stayed correct, because only the *ordering* and
    /// comparisons used the converted value. Comparisons must use `Double($0)`.
    func testMemoryComparisonUsesNumericConversionNotBitPattern() {
        XCTAssertTrue(ProcessQuery("memory > 1").matches(chrome))
        XCTAssertTrue(ProcessQuery("memory > 3000000000").matches(chrome))
        XCTAssertFalse(ProcessQuery("memory > 4000000000").matches(chrome))
        // A bit-pattern reinterpretation of 3.4e9 is a denormal near zero, which would
        // fail even this comparison against 1 byte.
        XCTAssertTrue(ProcessQuery("memory > 1B").matches(chrome))
    }

    func testThreadComparisonConvertsNumerically() {
        // makeProcess defaults to 8 threads.
        XCTAssertTrue(ProcessQuery("threads > 4").matches(chrome))
        XCTAssertFalse(ProcessQuery("threads > 100").matches(chrome))
    }

    func testTextComparisons() {
        XCTAssertTrue(ProcessQuery("user = root").matches(rootDaemon))
        XCTAssertFalse(ProcessQuery("user = root").matches(chrome))
        XCTAssertTrue(ProcessQuery("state = sleeping").matches(rootDaemon))
        XCTAssertFalse(ProcessQuery("state = sleeping").matches(chrome))
    }

    func testCommaSeparatedTermsAreCombinedWithAnd() {
        XCTAssertTrue(ProcessQuery("chrome, cpu > 5").matches(chrome))
        XCTAssertFalse(ProcessQuery("chrome, cpu > 50").matches(chrome))
        XCTAssertFalse(ProcessQuery("safari, cpu > 5").matches(chrome))
    }

    func testRestrictedMetricNeverSatisfiesAComparison() {
        // A process whose CPU macOS refused has no value. Treating it as 0 would let it
        // silently satisfy "cpu < 50" and imply a measurement that was never taken.
        XCTAssertFalse(ProcessQuery("cpu > 0").matches(rootDaemon))
        XCTAssertFalse(ProcessQuery("cpu < 50").matches(rootDaemon))
        XCTAssertFalse(ProcessQuery("memory > 0").matches(rootDaemon))
        // Text search still finds it, because identity data is available.
        XCTAssertTrue(ProcessQuery("configd").matches(rootDaemon))
    }

    func testUnparseableComparisonFallsBackToTextSearch() {
        // "cpu > banana" is not a valid comparison; it must not silently match everything.
        XCTAssertFalse(ProcessQuery("cpu > banana").matches(chrome))
    }

    func testUnknownFieldIsTreatedAsText() {
        XCTAssertFalse(ProcessQuery("colour = red").matches(chrome))
    }
}

final class ProcessFilterTests: XCTestCase {

    private let userApp = makeProcess(pid: 900, uid: 501, cpuPercent: .available(4))
    private let rootProcess = makeProcess(
        pid: 100, name: "launchd", executablePath: "/sbin/launchd",
        bundleIdentifier: nil, applicationName: nil, uid: 0, isApplication: false,
        cpuPercent: .unavailable(.permissionDenied)
    )
    private let otherUser = makeProcess(pid: 800, uid: 502, isApplication: false)

    func testMineMatchesOnlyCurrentUser() {
        XCTAssertTrue(ProcessFilter.mine.matches(userApp, currentUID: 501))
        XCTAssertFalse(ProcessFilter.mine.matches(rootProcess, currentUID: 501))
        XCTAssertFalse(ProcessFilter.mine.matches(otherUser, currentUID: 501))
    }

    func testSystemMatchesRootOwned() {
        XCTAssertTrue(ProcessFilter.system.matches(rootProcess, currentUID: 501))
        XCTAssertFalse(ProcessFilter.system.matches(userApp, currentUID: 501))
    }

    func testOtherUsersExcludesRootAndSelf() {
        XCTAssertTrue(ProcessFilter.otherUsers.matches(otherUser, currentUID: 501))
        XCTAssertFalse(ProcessFilter.otherUsers.matches(rootProcess, currentUID: 501))
        XCTAssertFalse(ProcessFilter.otherUsers.matches(userApp, currentUID: 501))
    }

    func testRestrictedMatchesProcessesTheKernelRefused() {
        XCTAssertTrue(ProcessFilter.restricted.matches(rootProcess, currentUID: 501))
        XCTAssertFalse(ProcessFilter.restricted.matches(userApp, currentUID: 501))
    }

    func testApplicationsFilter() {
        XCTAssertTrue(ProcessFilter.applications.matches(userApp, currentUID: 501))
        XCTAssertFalse(ProcessFilter.applications.matches(rootProcess, currentUID: 501))
    }

    func testAllMatchesEverything() {
        for process in [userApp, rootProcess, otherUser] {
            XCTAssertTrue(ProcessFilter.all.matches(process, currentUID: 501))
        }
    }
}

final class ExporterTests: XCTestCase {

    /// Plain names, so tests can split on commas without needing a CSV parser.
    private var set: ProcessSnapshotSet {
        ProcessSnapshotSet(
            timestamp: Date(timeIntervalSince1970: 1_700_000_000),
            processes: [
                makeProcess(pid: 1, name: "alpha", cpuPercent: .available(1.5)),
                makeProcess(
                    pid: 2, name: "beta",
                    cpuPercent: .unavailable(.permissionDenied),
                    memoryFootprint: .unavailable(.permissionDenied)
                ),
            ],
            restrictedCount: 1,
            collectionDuration: 0.01
        )
    }

    private var commaSet: ProcessSnapshotSet {
        ProcessSnapshotSet(
            timestamp: Date(timeIntervalSince1970: 1_700_000_000),
            processes: [makeProcess(pid: 3, name: "beta,with comma")],
            restrictedCount: 0,
            collectionDuration: 0.01
        )
    }

    func testCSVLeavesRestrictedMetricsEmptyRatherThanZero() {
        let csv = Exporter.processes(set, format: .csv)
        let lines = csv.split(separator: "\n").map(String.init)
        XCTAssertEqual(lines.count, 3)

        let header = lines[0].split(separator: ",").map(String.init)
        guard let cpuIndex = header.firstIndex(of: "cpu_percent"),
              let memoryIndex = header.firstIndex(of: "memory_footprint_bytes")
        else { return XCTFail("expected cpu and memory columns") }

        // Field-level check: the restricted row's cpu and memory cells must be empty.
        // An export must never imply a measurement that was never taken.
        let restricted = lines[2].split(separator: ",", omittingEmptySubsequences: false)
            .map(String.init)
        XCTAssertEqual(restricted[cpuIndex], "")
        XCTAssertEqual(restricted[memoryIndex], "")

        let measured = lines[1].split(separator: ",", omittingEmptySubsequences: false)
            .map(String.init)
        XCTAssertEqual(measured[cpuIndex], "1.50")
    }

    func testCSVEscapesCommas() {
        let csv = Exporter.processes(commaSet, format: .csv)
        XCTAssertTrue(csv.contains("\"beta,with comma\""))
    }

    func testRedactedExportsRemoveNamesWithoutLosingMeasuredValues() throws {
        for format in Exporter.Format.allCases {
            let output = Exporter.processes(set, format: format, privacy: .redacted)
            XCTAssertFalse(output.contains("alpha"), format.rawValue)
            XCTAssertFalse(output.contains("beta"), format.rawValue)
            XCTAssertTrue(output.contains("Process 1"), format.rawValue)
        }
        let json = Exporter.processes(set, format: .json, privacy: .redacted)
        let parsed = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        let rows = try XCTUnwrap(parsed["processes"] as? [[String: Any]])
        XCTAssertEqual(rows[0]["cpu_percent"] as? String, "1.50")
        for row in rows {
            XCTAssertNil(row["user"])
            XCTAssertNil(row["bundle_identifier"])
            XCTAssertNil(row["executable_path"])
        }
    }

    func testCSVNeutralizesFormulaLikeProcessNames() {
        for name in ["=1+1", "+1+1", "-1+1", "@SUM(A1)", "   =1+1", "\t=1+1"] {
            let snapshot = ProcessSnapshotSet(timestamp: Date(), processes: [makeProcess(pid: 3, name: name)],
                                              restrictedCount: 0, collectionDuration: 0.01)
            let csv = Exporter.processes(snapshot, format: .csv)
            XCTAssertTrue(csv.contains("'" + name), name)
        }
    }

    func testJSONIsValidAndOmitsMissingFields() throws {
        let json = Exporter.processes(set, format: .json)
        let parsed = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any]
        XCTAssertEqual(parsed?["process_count"] as? Int, 2)
        XCTAssertEqual(parsed?["restricted_count"] as? Int, 1)
        let processes = parsed?["processes"] as? [[String: Any]]
        XCTAssertEqual(processes?.count, 2)
        XCTAssertNil(processes?[1]["cpu_percent"])
    }

    func testJSONLinesEmitsOneObjectPerProcess() throws {
        let lines = Exporter.processes(set, format: .jsonLines).split(separator: "\n")
        XCTAssertEqual(lines.count, 2)
        for line in lines {
            XCTAssertNoThrow(try JSONSerialization.jsonObject(with: Data(line.utf8)))
        }
    }
}

final class BottleneckDetectorTests: XCTestCase {

    func testNoSnapshotReportsNoEvidenceRatherThanGuessing() {
        let findings = BottleneckDetector().analyse(
            system: nil, processes: .empty, cpuHistory: []
        )
        XCTAssertEqual(findings.first?.confidence, .noEvidence)
    }

    func testEveryFindingCarriesEvidence() {
        let findings = BottleneckDetector().analyse(
            system: nil, processes: .empty, cpuHistory: []
        )
        for finding in findings {
            XCTAssertFalse(finding.evidence.isEmpty, "\(finding.title) had no evidence")
        }
    }
}
