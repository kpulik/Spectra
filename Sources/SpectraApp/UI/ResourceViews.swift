import SwiftUI
import SpectraCore

/// Shared scaffolding for the per-resource pages.
private struct ResourcePage<Content: View>: View {
    let content: Content
    init(@ViewBuilder content: () -> Content) { self.content = content() }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                content
            }
            .padding(18)
        }
    }
}

private struct CardRow<Content: View>: View {
    let content: Content
    init(@ViewBuilder content: () -> Content) { self.content = content() }

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 12)], spacing: 12) {
            content
        }
    }
}

/// Compact "top consumers" table used on several resource pages.
private struct TopProcessList: View {
    let title: String
    let processes: [ProcessSnapshot]
    let value: (ProcessSnapshot) -> String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: title)
            ForEach(processes) { process in
                HStack {
                    Text(process.name)
                        .font(Theme.tableValue)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text("PID \(process.pid)")
                        .font(Theme.caption)
                        .foregroundStyle(.tertiary)
                    Spacer(minLength: 8)
                    Text(value(process)).font(Theme.tableValue)
                }
            }
            if processes.isEmpty {
                Text("Collecting…").font(Theme.caption).foregroundStyle(.tertiary)
            }
        }
    }
}

// MARK: - CPU

struct CPUView: View {
    @Environment(AppModel.self) private var model
    private var vocab: Vocabulary { model.vocabulary }
    private var window: TimeInterval { model.preferences.values.graphWindowSeconds }

    var body: some View {
        ResourcePage {
            if let cpu = model.system?.cpu.value {
                CardRow {
                    MetricCard(title: "CPU", value: Format.percentFraction(cpu.total.busy),
                               valueColor: Theme.loadColor(cpu.total.busy))
                    MetricCard(title: "User", value: Format.percentFraction(cpu.total.user))
                    MetricCard(title: "System", value: Format.percentFraction(cpu.total.system))
                    MetricCard(title: "Idle", value: Format.percentFraction(cpu.total.idle))
                }

                VStack(alignment: .leading, spacing: 6) {
                    SectionHeader(title: "CPU usage", help: MetricHelp.cpuLoad)
                    MetricChart(
                        series: [
                            ChartSeries(id: "Total", points: model.history.points(.cpuTotal, over: window), color: Theme.graphLine),
                            ChartSeries(id: "System", points: model.history.points(.cpuSystem, over: window), color: Theme.graphSecondary, filled: false),
                        ],
                        window: window,
                        yAxisTitle: "CPU utilization (%)",
                        fixedMaximum: 100,
                        format: { Format.percent($0) },
                        height: 150
                    )
                }

                perCore(cpu)

                if let load = cpu.loadAverage {
                    HStack(spacing: 4) {
                        Text(vocab.label(.loadAverage))
                            .font(Theme.label)
                            .foregroundStyle(.secondary)
                        Text(load.map { String(format: "%.2f", $0) }.joined(separator: "  "))
                            .font(Theme.tableValue)
                        InfoTip(title: vocab.label(.loadAverage),
                                message: vocab.explanation(.loadAverage))
                    }
                }

                TopProcessList(title: "Top CPU", processes: model.topProcesses(by: .cpu, limit: 8)) {
                    $0.cpuPercent.value.map { Format.percent($0) } ?? "—"
                }
                restrictedNote
            } else {
                UnavailableCard(
                    title: "CPU data temporarily unavailable",
                    reason: model.system?.cpu.reason?.displayText
                        ?? "The system has not yet provided a valid CPU sample.",
                    symbol: "cpu"
                )
            }
        }
    }

    private func perCore(_ cpu: CPUSample) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: "Per-core usage")
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 92), spacing: 8)], spacing: 8) {
                ForEach(Array(cpu.perCore.enumerated()), id: \.offset) { index, core in
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Core \(index + 1)").font(Theme.caption).foregroundStyle(.tertiary)
                        Text(Format.percentFraction(core.busy))
                            .font(Theme.metricFont(size: 13, weight: .medium))
                            .foregroundStyle(Theme.loadColor(core.busy))
                        GeometryReader { geometry in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Color.primary.opacity(0.1))
                                Capsule()
                                    .fill(Theme.loadColor(core.busy))
                                    .frame(width: geometry.size.width * core.busy)
                            }
                        }
                        .frame(height: 4)
                    }
                    .padding(8)
                    .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 6))
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("Core \(index + 1): \(Format.percentFraction(core.busy))")
                }
            }
        }
    }

    @ViewBuilder
    private var restrictedNote: some View {
        if model.processes.restrictedCount > 0 {
            Text("""
                Per-process CPU only accounts for processes macOS lets Spectra measure. \
                \(model.processes.restrictedCount) system processes are restricted, so the \
                individual figures will not add up to the total above.
                """)
                .font(Theme.caption)
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - Memory

struct MemoryView: View {
    @Environment(AppModel.self) private var model
    private var vocab: Vocabulary { model.vocabulary }
    private var window: TimeInterval { model.preferences.values.graphWindowSeconds }

    var body: some View {
        ResourcePage {
            if let memory = model.system?.memory {
                pressureHeadline(memory)
                CardRow {
                    MetricCard(title: vocab.label(.memoryUsed), value: Format.bytes(memory.used),
                               caption: Format.percentFraction(memory.usedFraction) + " of physical",
                               help: vocab.explanation(.memoryUsed))
                    MetricCard(title: vocab.label(.appMemory), value: Format.bytes(memory.appMemory))
                    MetricCard(title: vocab.label(.wired), value: Format.bytes(memory.wired),
                               help: vocab.explanation(.wired))
                    MetricCard(title: vocab.label(.compressed), value: Format.bytes(memory.compressed),
                               help: vocab.explanation(.compressed))
                    MetricCard(title: vocab.label(.cachedFiles), value: Format.bytes(memory.cachedFiles))
                    MetricCard(title: "Physical", value: Format.bytes(memory.total))
                }

                VStack(alignment: .leading, spacing: 6) {
                    SectionHeader(title: "Memory used")
                    MetricChart(
                        series: [ChartSeries(id: "Used", points: model.history.points(.memoryUsed, over: window), color: Theme.graphLine)],
                        window: window, yAxisTitle: "Memory used (% of physical memory)", fixedMaximum: 100,
                        format: { Format.percent($0) }, height: 130
                    )
                }

                if let swap = model.system?.swap.value {
                    VStack(alignment: .leading, spacing: 8) {
                        SectionHeader(title: vocab.label(.swap), help: vocab.explanation(.swap))
                        CardRow {
                            MetricCard(title: "Swap used", value: Format.bytes(swap.used))
                            MetricCard(title: "Swap size", value: Format.bytes(swap.total))
                            MetricCard(
                                title: "Swap ins",
                                value: memory.swapInRate.value.map { "\(Format.count($0))/s" }
                                    ?? memory.swapInRate.reason?.shortText ?? "—"
                            )
                            MetricCard(
                                title: "Swap outs",
                                value: memory.swapOutRate.value.map { "\(Format.count($0))/s" }
                                    ?? memory.swapOutRate.reason?.shortText ?? "—"
                            )
                        }
                    }
                }

                TopProcessList(title: "Top memory", processes: model.topProcesses(by: .memory, limit: 8)) {
                    $0.memoryFootprint.value.map { Format.bytes($0) } ?? "—"
                }
            } else {
                UnavailableCard(
                    title: "Memory data temporarily unavailable",
                    reason: "The system has not yet provided a valid memory sample.",
                    symbol: "memorychip"
                )
            }
        }
    }

    private func pressureHeadline(_ memory: MemorySample) -> some View {
        let level = memory.pressureLevel.value
        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(vocab.label(.memoryPressure))
                        .font(Theme.label)
                        .foregroundStyle(.secondary)
                    InfoTip(title: vocab.label(.memoryPressure),
                            message: vocab.explanation(.memoryPressure))
                }
                Text(level?.displayName ?? memory.pressureLevel.reason?.displayText ?? "Unavailable")
                    .font(Theme.displayValue)
                    .foregroundStyle(level.map { Theme.pressureColor($0) } ?? .secondary)
            }
            Spacer()
            if let free = memory.freePercentage.value {
                VStack(alignment: .trailing, spacing: 2) {
                    Text("Kernel free level").font(Theme.caption).foregroundStyle(.secondary)
                    Text(Format.percent(free)).font(Theme.cardValue)
                }
            }
        }
        .padding(14)
        .background(
            (level.map { Theme.pressureColor($0) } ?? .secondary).opacity(0.08),
            in: RoundedRectangle(cornerRadius: 10)
        )
    }
}

// MARK: - GPU

struct GPUView: View {
    @Environment(AppModel.self) private var model
    private var vocab: Vocabulary { model.vocabulary }
    private var window: TimeInterval { model.preferences.values.graphWindowSeconds }

    var body: some View {
        ResourcePage {
            if let gpu = model.system?.gpu.value {
                Text(gpu.name).font(.title3.weight(.medium))
                CardRow {
                    availabilityCard("Device", gpu.deviceUtilization) { Format.percent($0) }
                    availabilityCard("Renderer", gpu.rendererUtilization) { Format.percent($0) }
                    availabilityCard("Tiler", gpu.tilerUtilization) { Format.percent($0) }
                    availabilityCard("In-use memory", gpu.inUseMemory) { Format.bytes($0) }
                }
                VStack(alignment: .leading, spacing: 6) {
                    SectionHeader(title: vocab.label(.gpuUtilisation) + " utilisation",
                                  help: vocab.explanation(.gpuUtilisation))
                    MetricChart(
                        series: [ChartSeries(id: "GPU", points: model.history.points(.gpuUtilisation, over: window), color: Theme.graphLine)],
                        window: window, yAxisTitle: "GPU utilization (%)", fixedMaximum: 100,
                        format: { Format.percent($0) }, height: 140
                    )
                }
                Text("""
                    Apple publishes no supported API for GPU utilisation. These figures come \
                    from the graphics driver's own performance statistics in the IORegistry, \
                    and per-process GPU attribution is not exposed at all.
                    """)
                    .font(Theme.caption)
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                UnavailableCard(
                    title: "GPU monitoring unavailable",
                    reason: model.system?.gpu.reason?.displayText
                        ?? "No graphics accelerator on this Mac publishes performance statistics.",
                    symbol: "display"
                )
            }
        }
    }

    private func availabilityCard<T: Sendable>(
        _ title: String, _ value: Availability<T>, format: @escaping (T) -> String
    ) -> some View {
        MetricCard(
            title: title,
            value: value.value.map(format) ?? value.reason?.shortText ?? "—"
        )
    }
}

// MARK: - Energy

struct EnergyView: View {
    @Environment(AppModel.self) private var model
    private var vocab: Vocabulary { model.vocabulary }

    var body: some View {
        ResourcePage {
            if let watts = model.system?.sensors.value?.systemPower.value {
                // Real measurement first, estimates second.
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 4) {
                            Text(vocab.label(.systemPower))
                                .font(Theme.label)
                                .foregroundStyle(.secondary)
                            InfoTip(
                                title: vocab.label(.systemPower),
                                message: """
                                    Total power the Mac is drawing right now, measured by the \
                                    system management controller. This figure is a real \
                                    measurement. The per-process watt estimates below are not: \
                                    they divide this number up in proportion to measured \
                                    activity.
                                    """
                            )
                        }
                        Text(String(format: "%.1f W", watts))
                            .font(Theme.displayValue)
                    }
                    Spacer()
                    if let floor = model.energyIdleFloorWatts {
                        VStack(alignment: .trailing, spacing: 2) {
                            Text("Idle baseline").font(Theme.caption).foregroundStyle(.secondary)
                            Text(String(format: "%.1f W", floor)).font(Theme.cardValue)
                        }
                    }
                }
                .padding(14)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 4) {
                    Text("Spectra Energy Score")
                        .font(.callout.weight(.medium))
                    InfoTip(title: "Spectra Energy Score", message: vocab.explanation(.energyScore))
                }
                Text("""
                    This is Spectra's own score, not Apple's Energy Impact. Apple computes \
                    that number with an unpublished formula and exposes no API for it, so \
                    reproducing it under the same name would be a false claim of \
                    compatibility.

                    The score weighs measured CPU time, GPU time, idle wakeups and disk \
                    throughput. Use it to rank what is costing energy; the absolute value \
                    carries no unit. Where the SMC reports total system power, Spectra also \
                    apportions the part of that draw which exceeds the idle baseline, in \
                    proportion to each process's score.
                    """)
                    .font(Theme.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))

            TopProcessList(title: "Highest energy score", processes: model.topProcesses(by: .energy, limit: 10)) { process in
                guard let energy = process.energy.value else { return "—" }
                if let watts = energy.estimatedWatts, watts >= 0.01 {
                    return String(format: "%.1f  (~%.2f W)", energy.score, watts)
                }
                return String(format: "%.1f", energy.score)
            }

            CardRow {
                if let thermal = model.system?.thermal {
                    MetricCard(title: vocab.label(.thermalState), value: thermal.state.displayName,
                               help: vocab.explanation(.thermalState),
                               valueColor: Theme.thermalColor(thermal.state))
                    MetricCard(title: "Low Power Mode", value: thermal.lowPowerMode ? "On" : "Off")
                }
                if let power = model.system?.power.value {
                    MetricCard(title: "Power source", value: power.source.rawValue)
                    if power.hasBattery {
                        MetricCard(
                            title: "Battery",
                            value: power.percentage.value.map { Format.percent($0) }
                                ?? power.percentage.reason?.shortText ?? "—",
                            caption: power.isCharging ? "Charging" : (power.isCharged ? "Charged" : nil)
                        )
                        if let minutes = power.timeToEmptyMinutes.value {
                            MetricCard(title: "Time remaining",
                                       value: Format.duration(Double(minutes) * 60))
                        }
                        if let minutes = power.timeToFullMinutes.value {
                            MetricCard(title: "Time to full",
                                       value: Format.duration(Double(minutes) * 60))
                        }
                    }
                }
            }

            BatteryHealthCard()

            TopProcessList(title: "Most " + vocab.label(.idleWakeups).lowercased(), processes: model.topProcesses(by: .wakeups, limit: 8)) {
                $0.idleWakeupsPerSecond.value.map { "\(Format.count($0))/s" } ?? "—"
            }
        }
    }
}

// MARK: - Disk

struct DiskView: View {
    @Environment(AppModel.self) private var model
    private var vocab: Vocabulary { model.vocabulary }
    @State private var mode: Mode = .combined

    enum Mode: String, CaseIterable, Identifiable {
        case read, write, combined, operations
        var id: String { rawValue }
        var displayName: String { rawValue.capitalized }
    }

    private var window: TimeInterval { model.preferences.values.graphWindowSeconds }

    var body: some View {
        ResourcePage {
            if let disk = model.system?.disk.value {
                CardRow {
                    MetricCard(title: vocab.label(.diskRead), value: Format.byteRate(disk.readRate))
                    MetricCard(title: vocab.label(.diskWrite), value: Format.byteRate(disk.writeRate))
                    MetricCard(title: "Read ops", value: Format.countRate(disk.readOpsRate))
                    MetricCard(title: "Write ops", value: Format.countRate(disk.writeOpsRate))
                    MetricCard(title: "Total read", value: Format.bytes(disk.readBytesTotal))
                    MetricCard(title: "Total written", value: Format.bytes(disk.writeBytesTotal))
                }

                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        SectionHeader(title: "Disk activity")
                        Picker("", selection: $mode) {
                            ForEach(Mode.allCases) { Text($0.displayName).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        .frame(width: 300)
                    }
                    MetricChart(
                        series: chartSeries,
                        window: window,
                        yAxisTitle: mode == .operations
                            ? "Disk operations per second"
                            : "Disk throughput (bytes per second)",
                        minimumMaximum: mode == .operations ? 1 : 1_000_000,
                        format: { mode == .operations ? Format.countRate($0) : Format.byteRate($0) },
                        height: 140
                    )
                }

                VStack(alignment: .leading, spacing: 8) {
                    SectionHeader(title: "Devices")
                    ForEach(disk.devices) { device in
                        HStack {
                            Text(device.name).font(Theme.tableValue)
                            Spacer()
                            Text("R \(Format.bytes(device.readBytes))  W \(Format.bytes(device.writeBytes))")
                                .font(Theme.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                diskHealth

                TopProcessList(title: "Top disk writers", processes: model.topProcesses(by: .diskWrite, limit: 8)) {
                    $0.diskWriteRate.value.map { Format.byteRate($0) } ?? "—"
                }
            } else {
                UnavailableCard(
                    title: "Disk statistics unavailable",
                    reason: model.system?.disk.reason?.displayText ?? "No block storage driver reported statistics.",
                    symbol: "internaldrive"
                )
            }
        }
    }

    @ViewBuilder
    private var diskHealth: some View {
        if let health = model.system?.diskHealth.value {
            VStack(alignment: .leading, spacing: 8) {
                SectionHeader(
                    title: "Startup disk health",
                    help: "SMART/NVMe information reported by macOS for the startup disk. Remaining life is the drive's wear counter, not free storage space."
                )
                CardRow {
                    MetricCard(title: "SMART status", value: health.smartStatus)
                    if let life = health.remainingLifePercent {
                        MetricCard(title: "Remaining life", value: "\(life)%",
                                   caption: health.percentageUsed.map { "\($0)% wear used" })
                    }
                    if let spare = health.availableSpare {
                        MetricCard(
                            title: "Available spare", value: "\(spare)%",
                            caption: health.availableSpareThreshold.map { "threshold \($0)%" }
                        )
                    }
                    if let errors = health.mediaErrors {
                        MetricCard(title: "Media errors", value: Format.count(Double(errors)))
                    }
                    if let hours = health.powerOnHours {
                        MetricCard(title: "Power-on time", value: Format.duration(Double(hours) * 3_600))
                    }
                    if let shutdowns = health.unsafeShutdowns {
                        MetricCard(title: "Unsafe shutdowns", value: Format.count(Double(shutdowns)))
                    }
                }
                Text("Startup disk \(health.deviceIdentifier). These are raw drive counters, not a prediction of failure.")
                    .font(Theme.caption).foregroundStyle(.tertiary)
            }
        } else if let reason = model.system?.diskHealth.reason, reason != .warmingUp {
            UnavailableCard(title: "Startup disk health unavailable", reason: reason.displayText,
                            symbol: "internaldrive")
        }
    }

    private var chartSeries: [ChartSeries] {
        switch mode {
        case .read:
            [ChartSeries(id: "Read", points: model.history.points(.diskRead, over: window), color: Theme.graphLine)]
        case .write:
            [ChartSeries(id: "Write", points: model.history.points(.diskWrite, over: window), color: Theme.graphSecondary)]
        case .combined:
            [
                ChartSeries(id: "Read", points: model.history.points(.diskRead, over: window), color: Theme.graphLine),
                ChartSeries(id: "Write", points: model.history.points(.diskWrite, over: window), color: Theme.graphSecondary, filled: false),
            ]
        case .operations:
            [
                ChartSeries(id: "Read operations", points: model.history.points(.diskReadOperations, over: window), color: Theme.graphLine),
                ChartSeries(id: "Write operations", points: model.history.points(.diskWriteOperations, over: window), color: Theme.graphSecondary, filled: false),
            ]
        }
    }
}

// MARK: - Network

struct NetworkView: View {
    @Environment(AppModel.self) private var model
    private var vocab: Vocabulary { model.vocabulary }
    @State private var showPackets = false

    private var window: TimeInterval { model.preferences.values.graphWindowSeconds }

    var body: some View {
        ResourcePage {
            if let network = model.system?.network.value {
                CardRow {
                    MetricCard(title: vocab.label(.networkIn), value: Format.byteRate(network.bytesInRate))
                    MetricCard(title: vocab.label(.networkOut), value: Format.byteRate(network.bytesOutRate))
                    MetricCard(title: "Packets in", value: Format.countRate(network.packetsInRate))
                    MetricCard(title: "Packets out", value: Format.countRate(network.packetsOutRate))
                    MetricCard(title: "Total received", value: Format.bytes(network.bytesInTotal))
                    MetricCard(title: "Total sent", value: Format.bytes(network.bytesOutTotal))
                }

                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        SectionHeader(title: showPackets ? "Network packets" : "Network throughput")
                        Picker("", selection: $showPackets) {
                            Text("Data").tag(false)
                            Text("Packets").tag(true)
                        }
                        .pickerStyle(.segmented)
                        .frame(width: 160)
                    }
                    MetricChart(
                        series: chartSeries,
                        window: window,
                        yAxisTitle: showPackets ? "Network packets per second" : "Network throughput (bytes per second)",
                        minimumMaximum: showPackets ? 1 : 100_000,
                        format: { showPackets ? Format.countRate($0) : Format.byteRate($0) },
                        height: 140
                    )
                }

                VStack(alignment: .leading, spacing: 8) {
                    SectionHeader(title: "Interfaces")
                    ForEach(network.interfaces) { interface in
                        HStack {
                            Text(interface.id).font(Theme.tableValue)
                            Text(interface.kind.rawValue).font(Theme.caption).foregroundStyle(.tertiary)
                            Spacer()
                            Text("↓ \(Format.byteRate(interface.bytesInRate))  ↑ \(Format.byteRate(interface.bytesOutRate))")
                                .font(Theme.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                Text("""
                    macOS does not expose per-process network attribution through a supported \
                    public API, so Spectra reports throughput per interface rather than per \
                    process.
                    """)
                    .font(Theme.caption)
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                UnavailableCard(
                    title: "Network statistics unavailable",
                    reason: model.system?.network.reason?.displayText ?? "The interface list could not be read.",
                    symbol: "network"
                )
            }
        }
    }

    private var chartSeries: [ChartSeries] {
        if showPackets {
            [
                ChartSeries(id: "Received", points: model.history.points(.networkPacketsIn, over: window), color: Theme.graphLine),
                ChartSeries(id: "Sent", points: model.history.points(.networkPacketsOut, over: window), color: Theme.graphSecondary, filled: false),
            ]
        } else {
            [
                ChartSeries(id: "Received", points: model.history.points(.networkIn, over: window), color: Theme.graphLine),
                ChartSeries(id: "Sent", points: model.history.points(.networkOut, over: window), color: Theme.graphSecondary, filled: false),
            ]
        }
    }
}
