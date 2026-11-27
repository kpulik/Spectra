import XCTest
@testable import SpectraCore

/// The three suppression mechanisms are the whole point of the feature, so each is proven
/// on its own: a spike must not alert, a value hovering on the line must not flap, and a
/// sustained problem must not notify on every sample.
final class AlertEngineTests: XCTestCase {

    private let t0 = Date(timeIntervalSince1970: 3_000_000)
    private var engine = AlertEngine()

    override func setUp() {
        super.setUp()
        engine = AlertEngine()
    }

    private func rule(
        threshold: Double = 90, duration: TimeInterval = 10, cooldown: TimeInterval = 300,
        comparison: AlertComparison = .above
    ) -> AlertRule {
        AlertRule(
            metric: .cpuTotal, comparison: comparison, threshold: threshold,
            duration: duration, cooldown: cooldown
        )
    }

    private func feed(
        _ rule: AlertRule, _ value: Double, _ offset: TimeInterval
    ) -> [AlertEvent] {
        engine.evaluate(
            rules: [rule], values: [.cpuTotal: value], now: t0.addingTimeInterval(offset)
        )
    }

    // MARK: Debounce

    func testBriefSpikeNeverFires() {
        // "CPU briefly hit 91%" is exactly what section 51 says must not alert.
        let rule = rule()
        XCTAssertTrue(feed(rule, 91, 0).isEmpty)
        XCTAssertTrue(feed(rule, 50, 1).isEmpty)
        XCTAssertTrue(feed(rule, 50, 20).isEmpty)
        XCTAssertEqual(engine.phase(for: rule), .idle)
    }

    func testSustainedBreachFiresOnceTheDurationElapses() {
        let rule = rule()
        XCTAssertTrue(feed(rule, 95, 0).isEmpty, "fired before the debounce window")
        XCTAssertTrue(feed(rule, 95, 5).isEmpty, "fired halfway through the window")
        let events = feed(rule, 95, 10)
        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(events.first?.kind, .triggered)
        XCTAssertEqual(events.first?.metric, .cpuTotal)
    }

    func testDebounceRestartsAfterTheConditionLapses() {
        let rule = rule()
        _ = feed(rule, 95, 0)
        _ = feed(rule, 50, 5)      // lapsed, window resets
        _ = feed(rule, 95, 6)      // starts again
        XCTAssertTrue(feed(rule, 95, 12).isEmpty, "window did not restart")
        XCTAssertEqual(feed(rule, 95, 16).count, 1)
    }

    func testZeroDurationFiresImmediately() {
        let rule = rule(duration: 0)
        XCTAssertEqual(feed(rule, 95, 0).count, 1)
    }

    // MARK: Hysteresis

    func testValueHoveringOnTheThresholdDoesNotFlap() {
        let rule = rule()
        _ = feed(rule, 95, 0)
        XCTAssertEqual(feed(rule, 95, 10).count, 1)   // fires

        // Dropping just below the threshold is not recovery: 89.9 is inside the band.
        XCTAssertTrue(feed(rule, 89.9, 11).isEmpty, "resolved inside the hysteresis band")
        XCTAssertTrue(feed(rule, 90.1, 12).isEmpty, "re-fired inside the hysteresis band")
        XCTAssertTrue(feed(rule, 89.5, 13).isEmpty)
    }

    func testResolvesOnlyAfterClearingTheBand() {
        let rule = rule()
        _ = feed(rule, 95, 0)
        _ = feed(rule, 95, 10)
        // 90 - max(90*0.05, 1) = 85.5
        XCTAssertTrue(feed(rule, 86, 11).isEmpty, "resolved above the clear threshold")
        let events = feed(rule, 80, 12)
        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(events.first?.kind, .resolved)
        XCTAssertEqual(engine.phase(for: rule), .idle)
    }

    func testClearThresholdDirectionFollowsComparison() {
        let above = rule(threshold: 90, comparison: .above)
        XCTAssertLessThan(above.clearThreshold, 90)
        let below = rule(threshold: 20, comparison: .below)
        XCTAssertGreaterThan(below.clearThreshold, 20)
    }

    func testSmallThresholdsStillGetAUsableBand() {
        // 5% of 2 is 0.1, too tight to be meaningful; the floor takes over.
        let small = rule(threshold: 2)
        XCTAssertEqual(small.clearThreshold, 2 - AlertEngine.minimumHysteresis, accuracy: 0.0001)
    }

    // MARK: Cooldown

    func testSustainedBreachRemindsOnlyAfterTheCooldown() {
        let rule = rule(cooldown: 60)
        _ = feed(rule, 95, 0)
        XCTAssertEqual(feed(rule, 95, 10).count, 1)          // first fire
        XCTAssertTrue(feed(rule, 95, 30).isEmpty, "notified inside the cooldown")
        XCTAssertTrue(feed(rule, 95, 69).isEmpty)
        let repeated = feed(rule, 95, 70)
        XCTAssertEqual(repeated.count, 1, "did not remind after the cooldown")
        XCTAssertEqual(repeated.first?.kind, .triggered)
        XCTAssertTrue(repeated.first?.message.contains("still") ?? false)
    }

    // MARK: Below rules and general safety

    func testBelowRulesFireWhenTheValueDrops() {
        let rule = AlertRule(
            metric: .batteryLevel, comparison: .below, threshold: 20, duration: 5, cooldown: 60
        )
        let low = engine.evaluate(rules: [rule], values: [.batteryLevel: 15], now: t0)
        XCTAssertTrue(low.isEmpty)
        let fired = engine.evaluate(
            rules: [rule], values: [.batteryLevel: 15], now: t0.addingTimeInterval(5)
        )
        XCTAssertEqual(fired.count, 1)
    }

    func testMissingMetricIsSkippedNotTreatedAsZero() {
        // A "below 20%" battery rule must not fire on a desktop with no battery.
        let rule = AlertRule(
            metric: .batteryLevel, comparison: .below, threshold: 20, duration: 0
        )
        XCTAssertTrue(engine.evaluate(rules: [rule], values: [:], now: t0).isEmpty)
    }

    func testDisabledRulesNeverFireAndResetTheirState() {
        var rule = rule()
        _ = feed(rule, 95, 0)
        rule.isEnabled = false
        XCTAssertTrue(feed(rule, 95, 30).isEmpty)
        XCTAssertEqual(engine.phase(for: rule), .idle)
    }

    func testResetClearsAllState() {
        let rule = rule()
        _ = feed(rule, 95, 0)
        engine.reset()
        XCTAssertEqual(engine.phase(for: rule), .idle)
        // Window starts over, so the next sample cannot fire immediately.
        XCTAssertTrue(feed(rule, 95, 1).isEmpty)
    }

    func testMultipleRulesEvaluateIndependently() {
        let cpu = AlertRule(metric: .cpuTotal, threshold: 90, duration: 0)
        let memory = AlertRule(metric: .memoryUsed, threshold: 95, duration: 0)
        let events = engine.evaluate(
            rules: [cpu, memory], values: [.cpuTotal: 99, .memoryUsed: 50], now: t0
        )
        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(events.first?.metric, .cpuTotal)
    }

    func testMessagesQuoteRealValues() {
        let rule = rule(duration: 0)
        let message = feed(rule, 97.5, 0).first?.message ?? ""
        // Compare against the formatter rather than raw digits: 97.5% renders as "98%",
        // because percentages above 10 drop the decimal noise.
        XCTAssertTrue(
            message.contains(AlertEngine.format(97.5, for: .cpuTotal)),
            "message did not include the measured value: \(message)"
        )
        XCTAssertTrue(
            message.contains(AlertEngine.format(90, for: .cpuTotal)),
            "message did not include the threshold: \(message)"
        )
    }
}

final class AlertValueExtractionTests: XCTestCase {

    func testNoSnapshotYieldsNoValues() {
        XCTAssertTrue(AlertEngine.values(from: nil).isEmpty)
    }

    func testFormattingUsesEachMetricsUnits() {
        XCTAssertEqual(AlertEngine.format(90, for: .cpuTotal), "90%")
        XCTAssertTrue(AlertEngine.format(95, for: .cpuTemperature).contains("°C"))
        XCTAssertTrue(AlertEngine.format(4200, for: .fanSpeed).contains("RPM"))
        XCTAssertTrue(AlertEngine.format(42, for: .systemPower).contains("W"))
    }

    func testEveryMetricHasASuggestedThreshold() {
        for metric in AlertMetric.allCases {
            XCTAssertGreaterThan(metric.suggestedThreshold, 0, "\(metric) has no default")
            XCTAssertFalse(metric.displayName.isEmpty)
        }
    }
}
