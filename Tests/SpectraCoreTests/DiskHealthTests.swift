import XCTest
@testable import SpectraCore

final class DiskHealthTests: XCTestCase {
    func testParsesNVMeHealthCountersAndCombinesWideValues() {
        let result = DiskHealthCollector.parse([
            "SMARTStatus": "Verified",
            "ParentWholeDisk": "disk0",
            "SolidState": true,
            "SMARTDeviceSpecificKeysMayVaryNotGuaranteed": [
                "PERCENTAGE_USED": 6,
                "AVAILABLE_SPARE": 100,
                "AVAILABLE_SPARE_THRESHOLD": 99,
                "MEDIA_ERRORS_0": 3,
                "MEDIA_ERRORS_1": 1,
                "NUM_ERROR_INFO_LOG_ENTRIES_0": 7,
                "POWER_ON_HOURS_0": 2_410,
                "UNSAFE_SHUTDOWNS_0": 17,
            ] as [String: Any],
        ])
        let health = result.value
        XCTAssertEqual(health?.deviceIdentifier, "disk0")
        XCTAssertEqual(health?.smartStatus, "Verified")
        XCTAssertEqual(health?.remainingLifePercent, 94)
        XCTAssertEqual(health?.availableSpare, 100)
        XCTAssertEqual(health?.mediaErrors, (UInt64(1) << 32) | 3)
        XCTAssertEqual(health?.errorLogEntries, 7)
        XCTAssertEqual(health?.powerOnHours, 2_410)
        XCTAssertEqual(health?.unsafeShutdowns, 17)
    }

    func testMissingOrUnsupportedSMARTIsUnavailableNotHealthy() {
        XCTAssertFalse(DiskHealthCollector.parse([:]).isAvailable)
        XCTAssertFalse(DiskHealthCollector.parse(["SMARTStatus": "Not Supported"]).isAvailable)
    }
}
