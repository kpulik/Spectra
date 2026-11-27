import XCTest
@testable import SpectraCore

final class FormatTests: XCTestCase {

    override func setUp() {
        super.setUp()
        Format.unitSystem = .binary
    }

    override func tearDown() {
        Format.unitSystem = .binary
        super.tearDown()
    }

    func testBinaryUnitsAreTheDefaultAndLabelsMatchTheMaths() {
        // A Mac sold as "24 GB" has exactly this many bytes; it must not read as 25.8.
        XCTAssertEqual(Format.bytes(UInt64(25_769_803_776)), "24 GiB")
        XCTAssertEqual(Format.bytes(UInt64(8_589_934_592)), "8.0 GiB")
        XCTAssertEqual(Format.bytes(UInt64(1023)), "1023 B")
        XCTAssertEqual(Format.bytes(UInt64(1024)), "1.0 KiB")
        XCTAssertEqual(Format.bytes(UInt64(1_048_576)), "1.0 MiB")
    }

    func testDecimalUnitsRelabelAndRescaleTogether() {
        // Switching systems must change both the divisor and the suffix, never one alone.
        Format.unitSystem = .decimal
        XCTAssertEqual(Format.bytes(UInt64(1000)), "1.0 KB")
        XCTAssertEqual(Format.bytes(UInt64(2_400_000)), "2.4 MB")
        XCTAssertEqual(Format.byteRate(2_400_000), "2.4 MB/s")
    }

    func testByteRateAppendsPerSecond() {
        XCTAssertEqual(Format.byteRate(2 * 1_048_576), "2.0 MiB/s")
    }

    func testPercentAvoidsDecimalNoise() {
        // AGENTS.md section 61: "18%" not "18.000000%".
        XCTAssertEqual(Format.percent(18), "18%")
        XCTAssertEqual(Format.percent(7.44), "7.4%")
        XCTAssertEqual(Format.percent(0), "0%")
        XCTAssertEqual(Format.percentFraction(0.234), "23%")
    }

    func testCPUTimeFormat() {
        XCTAssertEqual(Format.cpuTime(0), "0:00.00")
        XCTAssertEqual(Format.cpuTime(247.31), "4:07.31")
        XCTAssertEqual(Format.cpuTime(5025.5), "1:23:45.50")
    }

    func testDurationFormat() {
        XCTAssertEqual(Format.duration(47), "47s")
        XCTAssertEqual(Format.duration(134), "2m 14s")
        XCTAssertEqual(Format.duration(8040), "2h 14m")
        XCTAssertEqual(Format.duration(273_600), "3d 4h")
    }

    func testNegativeAndNonFiniteInputsDoNotProduceGarbage() {
        XCTAssertEqual(Format.bytes(-5.0), "0 B")
        XCTAssertEqual(Format.cpuTime(.nan), "—")
        XCTAssertEqual(Format.duration(-1), "—")
    }

    func testExactBytesForDetailViews() {
        XCTAssertTrue(Format.exactBytes(1_472_983_123).contains("bytes"))
    }
}

final class AvailabilityTests: XCTestCase {

    func testUnavailableNeverExposesAValue() {
        let a = Availability<Double>.unavailable(.permissionDenied)
        XCTAssertNil(a.value)
        XCTAssertFalse(a.isAvailable)
        XCTAssertEqual(a.reason, .permissionDenied)
    }

    func testReasonTextIsHumanReadable() {
        XCTAssertEqual(MetricUnavailableReason.permissionDenied.shortText, "Restricted")
        XCTAssertEqual(
            MetricUnavailableReason.notSupported("No public API").displayText,
            "No public API"
        )
    }

    func testMapPreservesUnavailability() {
        let a = Availability<Int>.unavailable(.warmingUp)
        XCTAssertEqual(a.map { Double($0) }.reason, .warmingUp)
        let b = Availability<Int>.available(3)
        XCTAssertEqual(b.map { $0 * 2 }.value, 6)
    }
}
