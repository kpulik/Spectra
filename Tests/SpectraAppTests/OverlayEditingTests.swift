import XCTest
@testable import SpectraApp
@testable import SpectraCore

final class OverlayGeometryTests: XCTestCase {
    func testSnappingAlignsNearbyScreenEdges() {
        let result = OverlayGeometry.snappedFrame(
            CGRect(x: 8, y: 695, width: 220, height: 100),
            in: CGRect(x: 0, y: 0, width: 1440, height: 800)
        )

        XCTAssertEqual(result.frame.origin.x, 0)
        XCTAssertEqual(result.frame.maxY, 800)
        XCTAssertEqual(result.edges, [.leading, .top])
    }

    func testSnappingLeavesAFrameAloneOutsideTheGuideDistance() {
        let frame = CGRect(x: 30, y: 100, width: 220, height: 100)
        let result = OverlayGeometry.snappedFrame(frame, in: CGRect(x: 0, y: 0, width: 1440, height: 800))

        XCTAssertEqual(result.frame, frame)
        XCTAssertTrue(result.edges.isEmpty)
    }

    func testResizeKeepsTopLeftAnchoredAndClampsToBounds() {
        let start = CGRect(x: 100, y: 200, width: 220, height: 100)
        let resized = OverlayGeometry.resizedFrame(
            from: start, translation: CGSize(width: 50, height: 30),
            minimum: CGSize(width: 150, height: 44), maximum: CGSize(width: 640, height: 900)
        )

        XCTAssertEqual(resized.minX, start.minX)
        XCTAssertEqual(resized.maxY, start.maxY)
        XCTAssertEqual(resized.size, CGSize(width: 270, height: 130))

        let clamped = OverlayGeometry.resizedFrame(
            from: start, translation: CGSize(width: -500, height: -500),
            minimum: CGSize(width: 150, height: 44), maximum: CGSize(width: 640, height: 900)
        )
        XCTAssertEqual(clamped.size, CGSize(width: 150, height: 44))
    }
}

final class OverlayItemOrderTests: XCTestCase {
    func testMovingAnItemBeforeAnotherPreservesAllConfiguredMetrics() {
        let cpu = MetricItem(metric: .cpu)
        let memory = MetricItem(metric: .memory)
        let network = MetricItem(metric: .networkIn)

        let moved = OverlayItemOrder.moving([cpu, memory, network], id: network.id, before: cpu.id)

        XCTAssertEqual(moved.map(\.id), [network.id, cpu.id, memory.id])
    }

    func testMovingForwardPlacesItemImmediatelyBeforeTarget() {
        let cpu = MetricItem(metric: .cpu)
        let memory = MetricItem(metric: .memory)
        let network = MetricItem(metric: .networkIn)

        let moved = OverlayItemOrder.moving([cpu, memory, network], id: cpu.id, before: network.id)

        XCTAssertEqual(moved.map(\.id), [memory.id, cpu.id, network.id])
    }
}

final class GlobalOverlayShortcutTests: XCTestCase {
    func testEveryShortcutUsesAUniqueVisibleChord() {
        let shortcuts = GlobalOverlayShortcut.allCases
        XCTAssertEqual(Set(shortcuts.map(\.symbol)).count, shortcuts.count)
        XCTAssertTrue(shortcuts.allSatisfy { !$0.displayName.isEmpty })
    }

    func testOlderPreferencesEnableTheDefaultShortcutWithoutBreakingDecoding() throws {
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
        let preferences = try JSONDecoder().decode(Preferences.self, from: Data(json.utf8))

        XCTAssertTrue(preferences.isGlobalOverlayShortcutEnabled)
        XCTAssertEqual(preferences.resolvedGlobalOverlayShortcut, .commandShiftO)
    }

    func testShortcutPreferencesRoundTripIncludingDisabledState() throws {
        var preferences = Preferences()
        preferences.isGlobalOverlayShortcutEnabled = false
        preferences.resolvedGlobalOverlayShortcut = .controlOptionO

        let data = try JSONEncoder().encode(preferences)
        let decoded = try JSONDecoder().decode(Preferences.self, from: data)

        XCTAssertFalse(decoded.isGlobalOverlayShortcutEnabled)
        XCTAssertEqual(decoded.resolvedGlobalOverlayShortcut, .controlOptionO)
    }
}
