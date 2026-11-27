import SwiftUI
import SpectraCore

/// Battery health: cycle count and capacity wear.
struct BatteryHealthCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let health = model.system?.batteryHealth.value {
            VStack(alignment: .leading, spacing: 10) {
                SectionHeader(
                    title: "Battery health",
                    help: """
                        Capacity health compares the charge the battery holds now against \
                        what it held when new. Cycle count is how many full charges it has \
                        been through; Apple rates recent Mac batteries for about 1000.

                        The condition line is Spectra's own reading of those two numbers. \
                        macOS does not publish its own condition verdict on this Mac.
                        """
                )
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 12)], spacing: 12) {
                    MetricCard(
                        title: "Capacity health",
                        value: health.healthPercent.value.map { Format.percent($0, decimals: 1) }
                            ?? health.healthPercent.reason?.shortText ?? "—",
                        caption: capacityCaption(health),
                        valueColor: healthColor(health.healthPercent.value)
                    )
                    MetricCard(
                        title: "Cycle count",
                        value: String(health.cycleCount),
                        caption: health.designCycleCount.map { "of \($0) rated" }
                    )
                    MetricCard(
                        title: "Condition",
                        value: health.derivedCondition,
                        caption: "Derived by Spectra",
                        valueColor: conditionColor(health.derivedCondition)
                    )
                    if let temperature = health.temperature.value {
                        MetricCard(
                            title: "Battery temperature",
                            value: String(format: "%.1f °C", temperature)
                        )
                    }
                }
                if let fraction = health.cycleFraction {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Cycles used").font(Theme.caption).foregroundStyle(.secondary)
                        GeometryReader { geometry in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Color.primary.opacity(0.12))
                                Capsule()
                                    .fill(fraction > 0.8 ? Color.orange : Color.accentColor)
                                    .frame(width: geometry.size.width * fraction)
                            }
                        }
                        .frame(height: 5)
                    }
                }
            }
        }
    }

    private func capacityCaption(_ health: BatteryHealth) -> String? {
        guard let current = health.currentCapacityMAh, let design = health.designCapacityMAh
        else { return nil }
        return "\(current) of \(design) mAh"
    }

    private func healthColor(_ percent: Double?) -> Color {
        guard let percent else { return .primary }
        // Apple's own service threshold is 80% of design capacity.
        return percent < 80 ? .red : (percent < 90 ? .orange : .primary)
    }

    private func conditionColor(_ condition: String) -> Color {
        switch condition {
        case "Service recommended": .red
        case "Showing wear": .orange
        default: .primary
        }
    }
}

/// What is currently stopping the Mac from sleeping.
///
/// A question every Mac owner eventually asks and that no comparable monitor answers
/// directly. The data is `IOPMCopyAssertionsByProcess`, the same source `pmset` reads.
struct WakeAssertionsView: View {
    @Environment(AppModel.self) private var model

    private var assertions: [WakeAssertion] { model.system?.wakeAssertions ?? [] }
    private var blocking: [WakeAssertion] { assertions.filter(\.preventsSleep) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(
                title: "What is keeping this Mac awake",
                help: """
                    Programs can ask macOS to stay awake while they work. This lists every \
                    such request currently held, and which of them actually block sleep.

                    Some entries only record that you are present, such as mouse movement, \
                    and do not prevent sleep on their own.
                    """
            )

            if assertions.isEmpty {
                Text("Nothing is holding this Mac awake.")
                    .font(Theme.caption)
                    .foregroundStyle(.secondary)
            } else {
                if blocking.isEmpty {
                    Text("Nothing is blocking sleep. The entries below only record activity.")
                        .font(Theme.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text("\(blocking.count) \(blocking.count == 1 ? "program is" : "programs are") preventing sleep.")
                        .font(Theme.caption)
                        .foregroundStyle(.orange)
                }

                ForEach(assertions) { assertion in
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: assertion.preventsSleep ? "moon.zzz.fill" : "hand.raised.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(assertion.preventsSleep ? Color.orange : Color.secondary.opacity(0.6))
                            .frame(width: 14)
                        VStack(alignment: .leading, spacing: 1) {
                            HStack(spacing: 6) {
                                Text(assertion.processName).font(Theme.tableValue)
                                Text("PID \(assertion.pid)")
                                    .font(Theme.caption)
                                    .foregroundStyle(.tertiary)
                            }
                            Text(assertion.explanation)
                                .font(Theme.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            Text(assertion.name)
                                .font(.system(size: 9, design: .monospaced))
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                        }
                        Spacer()
                    }
                    .padding(.vertical, 3)
                }
            }
        }
    }
}

/// Processes behaving unlike their learned norm.
struct AnomaliesView: View {
    @Environment(AppModel.self) private var model
    var compact = false

    var body: some View {
        if !model.anomalies.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                SectionHeader(
                    title: "Unusual for this Mac",
                    help: """
                        Spectra learns what each program normally uses on this machine and \
                        flags departures from that. It says nothing until it has watched a \
                        program for a while, and only reports a value that is both a large \
                        multiple of the usual figure and a genuine statistical outlier.

                        Unusual does not mean wrong. A video export legitimately uses far \
                        more than the same app sitting idle.
                        """
                )
                ForEach(model.anomalies.prefix(compact ? 3 : 10)) { anomaly in
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "chart.line.uptrend.xyaxis")
                            .font(.system(size: 10))
                            .foregroundStyle(.orange)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(anomaly.description)
                                .font(Theme.caption)
                                .fixedSize(horizontal: false, vertical: true)
                            if !compact {
                                Text("Learned from \(anomaly.sampleCount) observations.")
                                    .font(Theme.caption)
                                    .foregroundStyle(.tertiary)
                            }
                        }
                        Spacer()
                    }
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
        }
    }
}

/// Status line describing how much the baseline has learned so far.
struct BaselineStatusRow: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 6) {
            Text("Learned baselines: \(model.baselines.count) programs")
                .font(Theme.caption)
                .foregroundStyle(.tertiary)
            Spacer()
            Button("Forget everything") { model.baselines.removeAll() }
                .font(Theme.caption)
        }
    }
}
