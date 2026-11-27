import XCTest
@testable import SpectraCore

final class NetworkProcessParsingTests: XCTestCase {

    func testParsesCommaDelimitedLoggingFormat() {
        let row = NetworkProcessCollector.parse(line: "apsd.600,1012219,3355951,")
        XCTAssertEqual(row?.pid, 600)
        XCTAssertEqual(row?.inBytes, 1_012_219)
        XCTAssertEqual(row?.outBytes, 3_355_951)
    }

    /// Regression test: the streaming format leads with a timestamp whose fractional part
    /// also sits after a dot. Matching it as "name.pid" attributed every row to a
    /// fabricated pid and produced zero per-process network data.
    func testTimestampPrefixIsNotMistakenForAProcess() {
        let row = NetworkProcessCollector.parse(
            line: "18:40:48.854801 apsd.600                    1012830         3369383"
        )
        XCTAssertEqual(row?.pid, 600, "timestamp digits were parsed as the pid")
        XCTAssertEqual(row?.inBytes, 1_012_830)
        XCTAssertEqual(row?.outBytes, 3_369_383)
    }

    func testProcessNamesContainingDotsStillParse() {
        let row = NetworkProcessCollector.parse(line: "com.apple.WebKit.Networking.1234,50,60")
        XCTAssertEqual(row?.pid, 1234)
        XCTAssertEqual(row?.inBytes, 50)
    }

    func testHeaderAndJunkLinesAreRejected() {
        XCTAssertNil(NetworkProcessCollector.parse(line: "time  bytes_in  bytes_out"))
        XCTAssertNil(NetworkProcessCollector.parse(line: ""))
        XCTAssertNil(NetworkProcessCollector.parse(line: "just some words here"))
        // A row with a name but no counters is not usable.
        XCTAssertNil(NetworkProcessCollector.parse(line: "apsd.600"))
    }

    func testPurelyNumericNameIsRejected() {
        // "12345.678" is a number, not a process.
        XCTAssertNil(NetworkProcessCollector.parse(line: "12345.678 10 20"))
    }
}

final class GPUProcessParsingTests: XCTestCase {

    func testParsesPIDFromUserClientCreator() {
        XCTAssertEqual(GPUProcessCollector.parsePID(from: "pid 629, WindowServer"), 629)
        XCTAssertEqual(GPUProcessCollector.parsePID(from: "pid 1, launchd"), 1)
    }

    func testRejectsMalformedCreator() {
        XCTAssertNil(GPUProcessCollector.parsePID(from: "WindowServer"))
        XCTAssertNil(GPUProcessCollector.parsePID(from: ""))
    }
}

final class EnergyModelTests: XCTestCase {

    func testDemandIsNilWhenNothingWasMeasured() {
        // A restricted process must not score 0, which would rank it as certainly idle.
        XCTAssertNil(EnergyModel.demand(
            cpuPercent: nil, gpuPercent: nil, idleWakeupsPerSecond: nil, diskBytesPerSecond: nil
        ))
    }

    func testDemandCombinesMeasuredContributions() {
        let cpuOnly = EnergyModel.demand(
            cpuPercent: 10, gpuPercent: nil, idleWakeupsPerSecond: nil, diskBytesPerSecond: nil
        )
        XCTAssertEqual(cpuOnly ?? 0, 10 * EnergyModel.cpuWeightPerPercent, accuracy: 0.0001)

        // GPU time is weighted above CPU time, so equal percentages must not tie.
        let gpuOnly = EnergyModel.demand(
            cpuPercent: nil, gpuPercent: 10, idleWakeupsPerSecond: nil, diskBytesPerSecond: nil
        )
        XCTAssertGreaterThan(gpuOnly ?? 0, cpuOnly ?? 0)
    }

    func testWattsAreOnlyEstimatedAboveTheIdleFloor() {
        let model = EnergyModel()
        let a = ProcessIdentity(pid: 1, startTimeMicroseconds: 1)
        let b = ProcessIdentity(pid: 2, startTimeMicroseconds: 2)

        // First observation establishes the floor; nothing is attributable yet.
        let first = model.evaluate(demands: [a: 10, b: 30], systemPowerWatts: 20)
        XCTAssertEqual(first[a]?.estimatedWatts ?? -1, 0, accuracy: 0.0001)
        XCTAssertEqual(model.idleFloorWatts ?? 0, 20, accuracy: 0.0001)

        // Power rises 12 W above the floor, split 25/75 by demand.
        let second = model.evaluate(demands: [a: 10, b: 30], systemPowerWatts: 32)
        XCTAssertEqual(second[a]?.estimatedWatts ?? 0, 3, accuracy: 0.001)
        XCTAssertEqual(second[b]?.estimatedWatts ?? 0, 9, accuracy: 0.001)
    }

    func testScoreSurvivesWithoutAPowerReading() {
        let model = EnergyModel()
        let a = ProcessIdentity(pid: 1, startTimeMicroseconds: 1)
        let result = model.evaluate(demands: [a: 42], systemPowerWatts: nil)
        XCTAssertEqual(result[a]?.score ?? 0, 42, accuracy: 0.0001)
        // No measured power means no watt estimate, rather than a fabricated one.
        XCTAssertNil(result[a]?.estimatedWatts)
    }

    func testFloorTracksDownwards() {
        let model = EnergyModel()
        _ = model.evaluate(demands: [:], systemPowerWatts: 40)
        _ = model.evaluate(demands: [:], systemPowerWatts: 18)
        XCTAssertEqual(model.idleFloorWatts ?? 0, 18, accuracy: 0.0001)
    }
}

final class SensorNamingTests: XCTestCase {

    func testImplausibleTemperaturesAreRejected() {
        // An unknown machine must show fewer sensors, never nonsense ones.
        XCTAssertNil(SensorNaming.describe(key: "Tp01", value: 500))
        XCTAssertNil(SensorNaming.describe(key: "Tp01", value: -40))
        XCTAssertNil(SensorNaming.describe(key: "Tp01", value: .nan))
    }

    func testTemperatureFamiliesMapToCategories() {
        XCTAssertEqual(SensorNaming.describe(key: "Tp09", value: 76)?.category, .cpu)
        XCTAssertEqual(SensorNaming.describe(key: "Te05", value: 60)?.category, .cpu)
        XCTAssertEqual(SensorNaming.describe(key: "Tg0D", value: 65)?.category, .gpu)
        XCTAssertEqual(SensorNaming.describe(key: "TB0T", value: 35)?.category, .battery)
    }

    func testFanKeysOnlyAcceptSpeedRoles() {
        XCTAssertEqual(SensorNaming.describe(key: "F0Ac", value: 3400)?.category, .fan)
        XCTAssertEqual(SensorNaming.describe(key: "F0Mx", value: 5777)?.unit, .rpm)
        // Configuration keys are not speeds and must not appear as sensors.
        XCTAssertNil(SensorNaming.describe(key: "F0Sf", value: 1))
    }

    func testPowerAndVoltageRanges() {
        XCTAssertEqual(SensorNaming.describe(key: "PSTR", value: 42)?.unit, .watts)
        XCTAssertNil(SensorNaming.describe(key: "PSTR", value: 9999))
        XCTAssertEqual(SensorNaming.describe(key: "VP0R", value: 12)?.unit, .volts)
    }
}
