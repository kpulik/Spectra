import SwiftUI
import SpectraCore

/// The default screen. Its job is to answer "is my Mac healthy right now?" in about three
/// seconds (AGENTS.md section 39), so current state and anomalies come first and detail
/// comes last.
struct OverviewView: View {
    @Environment(AppModel.self) private var model

    private var window: TimeInterval { model.preferences.values.graphWindowSeconds }
    private var plain: Bool { model.preferences.values.languageMode == .plain }
    private var vocab: Vocabulary { model.vocabulary }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                ActiveAlertsBanner()
                healthSummary
                AnomaliesView(compact: true)
                cards
                if plain { explanation }
                topProcesses
                overhead
            }
            .padding(18)
        }
    }

    // MARK: - Health

    private var healthSummary: some View {
        let assessment = HealthAssessment(system: model.system)
        return HStack(spacing: 10) {
            Image(systemName: assessment.symbol)
                .font(.system(size: 22))
                .foregroundStyle(assessment.color)
            VStack(alignment: .leading, spacing: 2) {
                Text(assessment.headline)
                    .font(.title3.weight(.medium))
                Text(assessment.detail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(14)
        .background(assessment.color.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
    }

    // MARK: - Cards

    private var columns: [GridItem] {
        [GridItem(.adaptive(minimum: 168), spacing: 12)]
    }

    private var cards: some View {
        LazyVGrid(columns: columns, spacing: 12) {
            cpuCard
            memoryCard
            gpuCard
            diskCard
            networkCard
            thermalCard
            batteryCard
        }
    }

    private var cpuCard: some View {
        let cpu = model.system?.cpu
        return MetricCard(
            title: "CPU",
            value: cpu?.value.map { Format.percentFraction($0.total.busy) }
                ?? cpu?.reason?.shortText ?? "—",
            caption: cpu?.value.map {
                "User \(Format.percentFraction($0.total.user))  System \(Format.percentFraction($0.total.system))"
            },
            help: MetricHelp.cpuLoad,
            sparkline: model.history.points(.cpuTotal, over: window),
            sparkMaximum: 100,
            valueColor: cpu?.value.map { Theme.loadColor($0.total.busy) } ?? .primary
        )
    }

    private var memoryCard: some View {
        let memory = model.system?.memory
        let pressure = memory?.pressureLevel.value
        return MetricCard(
            title: vocab.isPlain ? "Memory" : "Memory",
            value: memory.map { Format.percentFraction($0.usedFraction) } ?? "—",
            caption: pressure.map { vocab.isPlain ? "\($0.displayName) strain" : "\($0.displayName) pressure" }
                ?? memory?.pressureLevel.reason?.shortText,
            captionColor: pressure.map { Theme.pressureColor($0) } ?? .secondary,
            help: vocab.explanation(.memoryPressure),
            sparkline: model.history.points(.memoryUsed, over: window),
            sparkMaximum: 100
        )
    }

    private var gpuCard: some View {
        let gpu = model.system?.gpu
        return MetricCard(
            title: vocab.label(.gpuUtilisation),
            value: gpu?.value?.deviceUtilization.value.map { Format.percent($0) }
                ?? gpu?.value?.deviceUtilization.reason?.shortText
                ?? gpu?.reason?.shortText ?? "—",
            caption: gpu?.value?.name,
            help: vocab.explanation(.gpuUtilisation),
            sparkline: model.history.points(.gpuUtilisation, over: window),
            sparkMaximum: 100
        )
    }

    private var diskCard: some View {
        let disk = model.system?.disk
        return MetricCard(
            title: "Disk",
            value: disk?.value.map { Format.byteRate($0.readRate + $0.writeRate) }
                ?? disk?.reason?.shortText ?? "—",
            caption: disk?.value.map {
                "R \(Format.byteRate($0.readRate))  W \(Format.byteRate($0.writeRate))"
            },
            sparkline: model.history.points(.diskTotal, over: window)
        )
    }

    private var networkCard: some View {
        let network = model.system?.network
        return MetricCard(
            title: "Network",
            value: network?.value.map { Format.byteRate($0.bytesInRate + $0.bytesOutRate) }
                ?? network?.reason?.shortText ?? "—",
            caption: network?.value.map {
                "↓ \(Format.byteRate($0.bytesInRate))  ↑ \(Format.byteRate($0.bytesOutRate))"
            },
            sparkline: model.history.points(.networkTotal, over: window)
        )
    }

    private var thermalCard: some View {
        let thermal = model.system?.thermal
        return MetricCard(
            title: vocab.isPlain ? "Heat" : "Thermal",
            value: thermal?.state.displayName ?? "—",
            caption: thermal?.lowPowerMode == true ? "Low Power Mode on" : nil,
            help: vocab.explanation(.thermalState),
            valueColor: thermal.map { Theme.thermalColor($0.state) } ?? .primary
        )
    }

    @ViewBuilder
    private var batteryCard: some View {
        if let power = model.system?.power.value, power.hasBattery {
            MetricCard(
                title: "Battery",
                value: power.percentage.value.map { Format.percent($0) }
                    ?? power.percentage.reason?.shortText ?? "—",
                caption: batteryCaption(power)
            )
        }
    }

    private func batteryCaption(_ power: PowerSample) -> String {
        if power.isCharging { return "Charging" }
        if power.isCharged { return "Charged" }
        if power.source == .acPower { return "On power adapter" }
        if let minutes = power.timeToEmptyMinutes.value {
            return "\(Format.duration(Double(minutes) * 60)) remaining"
        }
        return "On battery"
    }

    // MARK: - Plain-English explanation

    private var explanation: some View {
        let assessment = HealthAssessment(system: model.system)
        return VStack(alignment: .leading, spacing: 6) {
            SectionHeader(title: "What this means")
            Text(assessment.plainExplanation)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - Top consumers

    private var topProcesses: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: "Top processes")
            HStack(alignment: .top, spacing: 12) {
                topList("CPU", model.topProcesses(by: .cpu)) {
                    $0.cpuPercent.value.map { Format.percent($0) } ?? "—"
                }
                topList(vocab.label(.footprint), model.topProcesses(by: .memory)) {
                    $0.memoryFootprint.value.map { Format.bytes($0) } ?? "—"
                }
                topList(vocab.label(.idleWakeups), model.topProcesses(by: .wakeups)) {
                    $0.idleWakeupsPerSecond.value.map { "\(Format.count($0))/s" } ?? "—"
                }
            }
        }
    }

    private func topList(
        _ title: String,
        _ processes: [ProcessSnapshot],
        value: @escaping (ProcessSnapshot) -> String
    ) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(Theme.caption)
                .foregroundStyle(.tertiary)
            if processes.isEmpty {
                Text("Collecting…")
                    .font(Theme.tableValue)
                    .foregroundStyle(.tertiary)
            }
            ForEach(processes) { process in
                HStack(spacing: 6) {
                    Text(process.name)
                        .font(Theme.tableValue)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 6)
                    Text(value(process))
                        .font(Theme.tableValue)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
    }

    // MARK: - Spectra's own cost

    @ViewBuilder
    private var overhead: some View {
        if let usage = model.selfUsage {
            let rates = model.preferences.values.rates
            HStack(spacing: 14) {
                Text("Spectra overhead")
                    .font(Theme.caption)
                    .foregroundStyle(.tertiary)
                Text("CPU \(Format.percent(usage.cpuPercent))")
                    .font(Theme.caption)
                Text("Memory \(Format.bytes(usage.memoryFootprint))")
                    .font(Theme.caption)
                Text(
                    "Sampling \(Int(rates.system * 1000)) ms / processes \(Int(model.effectiveProcessSamplingInterval * 1000)) ms"
                    + (model.isUsingBackgroundProcessSampling ? " background" : "")
                )
                    .font(Theme.caption)
                Spacer()
                Text("\(model.processes.processes.count) processes, \(model.processes.restrictedCount) restricted")
                    .font(Theme.caption)
                    .foregroundStyle(.tertiary)
            }
            .foregroundStyle(.secondary)
        }
    }
}

/// Turns the current snapshot into a single verdict.
///
/// Deliberately conservative: it only claims a problem when a kernel-reported signal says
/// so (memory pressure, thermal state) or sustained saturation is visible. Guessing would
/// train users to ignore it.
struct HealthAssessment {
    let headline: String
    let detail: String
    let plainExplanation: String
    let symbol: String
    let color: Color

    init(system: SystemSnapshot?) {
        guard let system else {
            headline = "Starting up"
            detail = "Collecting the first samples."
            plainExplanation = "Spectra needs a moment to measure your Mac before it can say anything useful."
            symbol = "clock"
            color = .secondary
            return
        }

        let pressure = system.memory.pressureLevel.value
        let thermal = system.thermal.state
        let cpuBusy = system.cpu.value?.total.busy ?? 0

        if pressure == .critical {
            headline = "Memory is under critical pressure"
            detail = "macOS is struggling to find free memory."
            plainExplanation = """
                Your Mac has run short of memory and is working hard to cope, which usually \
                shows up as slowness. Closing an app that is using a lot of memory is the \
                most effective thing you can do.
                """
            symbol = "exclamationmark.triangle.fill"
            color = .red
        } else if thermal == .serious || thermal == .critical {
            headline = "Your Mac is thermally constrained"
            detail = "Thermal state is \(thermal.displayName.lowercased())."
            plainExplanation = """
                Your Mac is hot enough that macOS is slowing things down to cool off. This \
                is normal under heavy load and resolves on its own.
                """
            symbol = "thermometer.high"
            color = .orange
        } else if pressure == .warning {
            headline = "Memory pressure is elevated"
            detail = "macOS is compressing memory or using swap more heavily."
            plainExplanation = """
                Your Mac is managing memory more aggressively than usual. It is coping, but \
                closing something large would give it room.
                """
            symbol = "exclamationmark.circle"
            color = .orange
        } else if cpuBusy > 0.9 {
            headline = "CPU is heavily loaded"
            detail = "\(Format.percentFraction(cpuBusy)) of total CPU capacity is in use."
            plainExplanation = """
                Something is working the processor hard. If your Mac feels slow, the Top \
                processes list below shows what is responsible.
                """
            symbol = "gauge.with.dots.needle.67percent"
            color = .orange
        } else {
            headline = "Your Mac looks healthy"
            detail = "No memory, thermal or CPU issues detected."
            plainExplanation = """
                Nothing needs your attention. Memory pressure is normal, the machine is not \
                running hot, and the processor has headroom.
                """
            symbol = "checkmark.circle.fill"
            color = .green
        }
    }
}
