import XCTest
@testable import SpectraApp
@testable import SpectraCore

final class ProcessSamplingPolicyTests: XCTestCase {
    func testBackgroundSamplingUsesFiveSecondFloorOnlyWhenNoSurfaceNeedsProcesses() {
        XCTAssertEqual(
            ProcessSamplingPolicy.interval(
                configured: 2, mainWindowVisible: false, needsLiveProcessMetrics: false
            ),
            5
        )
        XCTAssertEqual(
            ProcessSamplingPolicy.interval(
                configured: 2, mainWindowVisible: true, needsLiveProcessMetrics: false
            ),
            2
        )
        XCTAssertEqual(
            ProcessSamplingPolicy.interval(
                configured: 2, mainWindowVisible: false, needsLiveProcessMetrics: true
            ),
            2
        )
        XCTAssertEqual(
            ProcessSamplingPolicy.interval(
                configured: 10, mainWindowVisible: false, needsLiveProcessMetrics: false
            ),
            10
        )
    }
}

final class ChartPointReducerTests: XCTestCase {

    func testAxisDurationLabelsCoverShortAndLongGraphWindows() {
        XCTAssertEqual(ChartAxisLabels.duration(30), "30 seconds")
        XCTAssertEqual(ChartAxisLabels.duration(60), "1 minute")
        XCTAssertEqual(ChartAxisLabels.duration(3_600), "1 hour")
    }

    func testShortWindowsUseSecondPrecisionTimeLabels() {
        let start = Date(timeIntervalSince1970: 1_000_000)
        XCTAssertNotEqual(
            ChartAxisLabels.time(start, for: 30),
            ChartAxisLabels.time(start.addingTimeInterval(15), for: 30)
        )
    }

    func testAccessibilitySummaryIncludesEverySeries() {
        let start = Date(timeIntervalSince1970: 1_000_000)
        let series = [
            ChartSeries(
                id: "Received",
                points: [TimeSeriesPoint(time: start, value: 2), TimeSeriesPoint(time: start.addingTimeInterval(1), value: 4)],
                color: .blue
            ),
            ChartSeries(
                id: "Sent",
                points: [TimeSeriesPoint(time: start, value: 1), TimeSeriesPoint(time: start.addingTimeInterval(1), value: 3)],
                color: .orange
            ),
        ]

        let description = ChartAccessibility.description(
            series: series, window: 60, yAxisTitle: "Network throughput",
            format: { String(format: "%.0f", $0) }
        )
        XCTAssertTrue(description.contains("Received: current 4"))
        XCTAssertTrue(description.contains("Sent: current 3"))
    }

    func testReductionPreservesEndpointsAndBucketExtremaWithinTheLimit() {
        let start = Date(timeIntervalSince1970: 1_000)
        let points = (0..<100).map { offset in
            TimeSeriesPoint(
                time: start.addingTimeInterval(Double(offset)),
                value: offset == 51 ? 100 : Double(offset % 4)
            )
        }

        let reduced = ChartPointReducer.reduce(points, maximumCount: 20)

        XCTAssertLessThanOrEqual(reduced.count, 20)
        XCTAssertEqual(reduced.first, points.first)
        XCTAssertEqual(reduced.last, points.last)
        XCTAssertTrue(reduced.contains { $0.value == 100 })
        XCTAssertEqual(reduced.map(\.time), reduced.map(\.time).sorted())
    }

    func testReductionLeavesShortSeriesUntouched() {
        let points = (0..<4).map {
            TimeSeriesPoint(time: Date(timeIntervalSince1970: Double($0)), value: Double($0))
        }
        XCTAssertEqual(ChartPointReducer.reduce(points, maximumCount: 20), points)
    }
}
