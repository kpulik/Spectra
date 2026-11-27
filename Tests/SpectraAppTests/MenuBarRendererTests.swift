import AppKit
import XCTest
@testable import SpectraApp
@testable import SpectraCore

/// The user-visible promise is "whatever config you pick is sized to show it all". These
/// assert that promise on the menu bar renderer rather than leaving it to inspection.
final class MenuBarRendererTests: XCTestCase {

    private func points(_ count: Int, value: Double = 50) -> [TimeSeriesPoint] {
        let start = Date(timeIntervalSince1970: 1_000_000)
        return (0..<count).map {
            TimeSeriesPoint(time: start.addingTimeInterval(Double($0)), value: value)
        }
    }

    private func segment(
        label: String? = "CPU", text: String? = "24%", graph: Bool = false, samples: Int = 30
    ) -> MenuBarSegment {
        MenuBarSegment(
            label: label, text: text, points: points(samples),
            graphMaximum: 100, showsGraph: graph
        )
    }

    func testTextOnlyConfigurationsUseNativeText() {
        // Text stays real text so it renders crisply and reads to VoiceOver.
        XCTAssertTrue(MenuBarRenderer.isTextOnly([segment(), segment()]))
        XCTAssertFalse(MenuBarRenderer.isTextOnly([segment(), segment(graph: true)]))
    }

    func testAttributedTitleIncludesLabelAndValue() {
        let title = MenuBarRenderer.attributedTitle(for: [segment()]).string
        XCTAssertTrue(title.contains("CPU"))
        XCTAssertTrue(title.contains("24%"))
    }

    func testLabelCanBeSuppressed() {
        let title = MenuBarRenderer.attributedTitle(for: [segment(label: nil)]).string
        XCTAssertFalse(title.contains("CPU"))
        XCTAssertTrue(title.contains("24%"))
    }

    func testImageWidthGrowsWithEachAddedMetric() {
        // The core sizing promise: more metrics means a wider item, never clipping.
        let one = MenuBarRenderer.image(for: [segment(graph: true)])
        let two = MenuBarRenderer.image(for: [segment(graph: true), segment(graph: true)])
        let three = MenuBarRenderer.image(
            for: [segment(graph: true), segment(graph: true), segment(graph: true)]
        )
        XCTAssertNotNil(one)
        XCTAssertGreaterThan(two!.size.width, one!.size.width)
        XCTAssertGreaterThan(three!.size.width, two!.size.width)
    }

    func testGraphAddsWidthOverValueAlone() {
        let valueOnly = MenuBarRenderer.image(for: [segment(graph: false)])!
        let withGraph = MenuBarRenderer.image(for: [segment(graph: true)])!
        XCTAssertGreaterThanOrEqual(
            withGraph.size.width - valueOnly.size.width, MenuBarRenderer.graphWidth
        )
    }

    func testGraphOnlyIsNarrowerThanValueAndGraph() {
        let graphOnly = MenuBarRenderer.image(
            for: [MenuBarSegment(label: nil, text: nil, points: points(30),
                                 graphMaximum: 100, showsGraph: true)]
        )!
        let both = MenuBarRenderer.image(for: [segment(graph: true)])!
        XCTAssertLessThan(graphOnly.size.width, both.size.width)
    }

    func testImageHeightMatchesTheMenuBarRegardlessOfContent() {
        for segments in [[segment()], [segment(graph: true)], Array(repeating: segment(graph: true), count: 5)] {
            let image = MenuBarRenderer.image(for: segments)
            XCTAssertEqual(image?.size.height, MenuBarRenderer.height)
        }
    }

    func testRendersAsTemplateSoItAdaptsToLightAndDarkMenuBars() {
        XCTAssertTrue(MenuBarRenderer.image(for: [segment(graph: true)])?.isTemplate ?? false)
    }

    func testEmptyConfigurationProducesNoImage() {
        XCTAssertNil(MenuBarRenderer.image(for: []))
    }

    func testGraphWithTooLittleHistoryStillProducesAnImage() {
        // A brand new metric has no history; it must draw a baseline, not vanish.
        let sparse = MenuBarSegment(
            label: "PWR", text: "12 W", points: points(1), graphMaximum: nil, showsGraph: true
        )
        let image = MenuBarRenderer.image(for: [sparse])
        XCTAssertNotNil(image)
        XCTAssertGreaterThan(image!.size.width, MenuBarRenderer.graphWidth)
    }

    func testLongerValuesClaimMoreWidth() {
        let short = MenuBarRenderer.image(for: [segment(text: "1%")])!
        let long = MenuBarRenderer.image(for: [segment(text: "1024.5 MiB/s")])!
        XCTAssertGreaterThan(long.size.width, short.size.width)
    }
}

final class MetricItemConfigurationTests: XCTestCase {

    func testDisplayStyleFlags() {
        XCTAssertTrue(MetricDisplayStyle.value.showsValue)
        XCTAssertFalse(MetricDisplayStyle.value.showsGraph)
        XCTAssertFalse(MetricDisplayStyle.graph.showsValue)
        XCTAssertTrue(MetricDisplayStyle.graph.showsGraph)
        XCTAssertTrue(MetricDisplayStyle.valueAndGraph.showsValue)
        XCTAssertTrue(MetricDisplayStyle.valueAndGraph.showsGraph)
    }

    func testEveryMetricHasLabelsAndIsSelectable() {
        for metric in MetricKind.allCases {
            XCTAssertFalse(metric.displayName.isEmpty, "\(metric) has no name")
            XCTAssertFalse(metric.shortLabel.isEmpty, "\(metric) has no short label")
        }
    }

    func testItemsSurvivePersistenceRoundTrip() throws {
        let items = [
            MetricItem(metric: .cpu, style: .valueAndGraph, showLabel: true),
            MetricItem(metric: .systemPower, style: .graph, showLabel: false),
        ]
        let data = try JSONEncoder().encode(items)
        let decoded = try JSONDecoder().decode([MetricItem].self, from: data)
        XCTAssertEqual(decoded, items)
    }

    func testItemSavedBeforeGraphWidthStillDecodes() throws {
        let id = UUID()
        let json = """
            {"id":"\(id.uuidString)","metric":"cpu",\
             "style":"valueAndGraph","showLabel":true}
            """
        let decoded = try JSONDecoder().decode(MetricItem.self, from: Data(json.utf8))

        XCTAssertEqual(decoded.id, id)
        XCTAssertEqual(decoded.metric, .cpu)
        XCTAssertEqual(decoded.style, .valueAndGraph)
        XCTAssertEqual(decoded.graphWidth, .standard)
    }

    func testConfiguredGraphWidthChangesMeasuredWidth() {
        let narrow = MenuBarRenderer.image(
            for: [MenuBarSegment(
                label: nil, text: nil, points: [], graphMaximum: 100,
                showsGraph: true, graphWidth: GraphWidth.narrow.points
            )]
        )
        let wide = MenuBarRenderer.image(
            for: [MenuBarSegment(
                label: nil, text: nil, points: [], graphMaximum: 100,
                showsGraph: true, graphWidth: GraphWidth.wide.points
            )]
        )

        XCTAssertEqual(wide!.size.width - narrow!.size.width,
                       GraphWidth.wide.points - GraphWidth.narrow.points,
                       accuracy: 0.01)
    }

    func testPreferencesFromAnEarlierVersionStillDecode() throws {
        // Metric cases were added, never renamed, so older stored preferences must load.
        let json = """
            {"languageMode":"technical","expertMode":false,"unitSystem":"binary",
             "pollingPreset":"normal","processPollingPreset":"balanced",
             "confirmBeforeQuit":true,"confirmForceQuit":true,"showMenuBar":true,
             "menuBarMode":"combined","menuBarItems":[],
             "overlayEnabled":false,"overlayLayout":"compact","overlayOpacity":0.85,
             "overlayClickThrough":false,"overlayAlwaysOnTop":true,"overlayCornerRadius":12,
             "overlayItems":[],"graphWindowSeconds":60,"historyRetentionEnabled":true,
             "perProcessNetworkEnabled":false,"launchAtLogin":false,"alertRules":[],
             "alertNotificationsEnabled":true,
             "processRules":{"favourites":[],"ignored":[]},"showIgnoredProcesses":false}
            """
        let decoded = try JSONDecoder().decode(Preferences.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.menuBarMode, .combined)
    }

    func testMenuBarModesExplainThemselves() {
        for mode in MenuBarMode.allCases {
            XCTAssertFalse(mode.displayName.isEmpty)
            XCTAssertGreaterThan(mode.explanation.count, 20)
        }
    }
}
