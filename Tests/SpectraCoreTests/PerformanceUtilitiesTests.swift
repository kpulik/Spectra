import XCTest
@testable import SpectraCore

final class SafetyAssessmentCacheTests: XCTestCase {
    func testPruningKeepsOnlyLiveProcessIdentities() {
        let classifier = SafetyClassifier()
        let first = makeProcess(pid: 10, startTime: 10, name: "First")
        let second = makeProcess(pid: 20, startTime: 20, name: "Second")
        var cache = SafetyAssessmentCache()

        _ = cache.assessment(for: first, classifier: classifier)
        _ = cache.assessment(for: second, classifier: classifier)
        cache.retainOnly([second.identity])

        XCTAssertEqual(cache.count, 1)
        XCTAssertEqual(cache.assessment(for: second, classifier: classifier).level, .safeToClose)
    }
}

final class TopRankerTests: XCTestCase {
    func testFindsOnlyTheHighestValuesInStableOrder() {
        let values = [2, 9, 4, 9, 7, 1]
        XCTAssertEqual(TopRanker.highest(in: values, limit: 3) { Double($0) }, [9, 9, 7])
    }

    func testSkipsUnavailableValuesAndHonoursZeroLimit() {
        XCTAssertEqual(
            TopRanker.highest(in: [1, 2, 3], limit: 2) { $0 == 2 ? nil : Double($0) },
            [3, 1]
        )
        XCTAssertTrue(TopRanker.highest(in: [1, 2, 3], limit: 0) { Double($0) }.isEmpty)
    }
}
