import XCTest
@testable import SpectraApp

@MainActor
final class CriticalUISmokeTests: XCTestCase {
    func testCriticalInteractionSurfacesRender() {
        XCTAssertTrue(UISmokeTest.run(verbose: false))
    }
}
