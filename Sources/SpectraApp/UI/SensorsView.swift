import SwiftUI
import SpectraCore

/// Hardware sensors: temperatures, fans and power draw.
///
/// Activity Monitor has no equivalent screen; this is the clearest place Spectra goes
/// beyond it, and matches what iStat Menus and Stats provide.
struct SensorsView: View {
    @Environment(AppModel.self) private var model
    @State private var showAllSensors = false
    private var vocab: Vocabulary { model.vocabulary }

    private var sensors: SensorSample? { model.system?.sensors.value }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if let sensors {
                    headline(sensors)
                    fans(sensors)
                    breakdown(sensors)
                    disclosure(sensors)
                    provenance
                } else {
                    UnavailableCard(
                        title: "Sensors unavailable",
                        reason: model.system?.sensors.reason?.displayText
                            ?? "This Mac did not report any readable sensors.",
                        symbol: "thermometer.medium"
                    )
                }
            }
            .padding(18)
        }
    }

    private func headline(_ sensors: SensorSample) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 168), spacing: 12)], spacing: 12) {
            temperatureCard("CPU", sensors.cpuTemperature)
            temperatureCard("GPU", sensors.gpuTemperature)
            temperatureCard("Battery", sensors.batteryTemperature)
            MetricCard(
                title: vocab.label(.systemPower),
                value: sensors.systemPower.value.map { String(format: "%.1f W", $0) }
                    ?? sensors.systemPower.reason?.shortText ?? "—",
                caption: vocab.isPlain ? "Measured by the hardware" : "Measured at the SMC",
                help: """
                    Total power the Mac is drawing right now, read directly from the system \
                    management controller. This is a real measurement, not an estimate.
                    """
            )
        }
    }

    private func temperatureCard(_ title: String, _ value: Availability<Double>) -> some View {
        MetricCard(
            title: "\(title) temperature",
            value: value.value.map { String(format: "%.1f °C", $0) }
                ?? value.reason?.shortText ?? "—",
            valueColor: value.value.map(temperatureColor) ?? .primary
        )
    }

    /// Thresholds are deliberately conservative: Apple Silicon runs hot by design and
    /// colouring 80 °C as a fault would be alarmist.
    private func temperatureColor(_ celsius: Double) -> Color {
        switch celsius {
        case ..<85: .primary
        case ..<95: .orange
        default: .red
        }
    }

    @ViewBuilder
    private func fans(_ sensors: SensorSample) -> some View {
        if !sensors.fans.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                SectionHeader(title: vocab.label(.fanSpeed))
                ForEach(sensors.fans) { fan in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text("Fan \(fan.index + 1)").font(Theme.tableValue)
                            Spacer()
                            Text("\(Int(fan.actual)) RPM")
                                .font(Theme.metricFont(size: 12, weight: .medium))
                            if let fraction = fan.fraction {
                                Text(Format.percentFraction(fraction))
                                    .font(Theme.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        if let fraction = fan.fraction {
                            GeometryReader { geometry in
                                ZStack(alignment: .leading) {
                                    Capsule().fill(Color.primary.opacity(0.12))
                                    Capsule()
                                        .fill(fraction > 0.85 ? Color.orange : Color.accentColor)
                                        .frame(width: geometry.size.width * fraction)
                                }
                            }
                            .frame(height: 5)
                        }
                        if let minimum = fan.minimum, let maximum = fan.maximum {
                            Text("Range \(Int(minimum))–\(Int(maximum)) RPM")
                                .font(Theme.caption)
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .padding(10)
                    .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
                }
            }
        }
    }

    private func breakdown(_ sensors: SensorSample) -> some View {
        let grouped = Dictionary(grouping: sensors.all, by: \.category)
        return VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: "Sensor groups")
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 10)], spacing: 10) {
                ForEach(SensorCategory.allCases) { category in
                    if let readings = grouped[category], !readings.isEmpty {
                        let values = readings.map(\.value)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(category.displayName)
                                .font(Theme.caption)
                                .foregroundStyle(.secondary)
                            Text(summary(readings))
                                .font(Theme.metricFont(size: 13, weight: .medium))
                            Text("\(readings.count) sensors, peak \(format(values.max() ?? 0, readings[0].unit))")
                                .font(Theme.caption)
                                .foregroundStyle(.tertiary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(9)
                        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 7))
                    }
                }
            }
        }
    }

    private func summary(_ readings: [SensorReading]) -> String {
        let values = readings.map(\.value)
        let mean = values.reduce(0, +) / Double(values.count)
        return format(mean, readings[0].unit) + " avg"
    }

    private func format(_ value: Double, _ unit: SensorUnit) -> String {
        switch unit {
        case .celsius: String(format: "%.1f °C", value)
        case .rpm: String(format: "%.0f RPM", value)
        case .watts: String(format: "%.2f W", value)
        case .volts: String(format: "%.2f V", value)
        case .amps: String(format: "%.2f A", value)
        case .none: String(format: "%.2f", value)
        }
    }

    private func disclosure(_ sensors: SensorSample) -> some View {
        DisclosureGroup(isExpanded: $showAllSensors) {
            VStack(spacing: 0) {
                ForEach(sensors.all) { reading in
                    HStack {
                        Text(reading.key)
                            .font(.system(size: 10, design: .monospaced))
                            .frame(width: 46, alignment: .leading)
                            .foregroundStyle(.secondary)
                        Text(reading.name)
                            .font(Theme.caption)
                            .lineLimit(1)
                        Spacer()
                        Text(reading.formattedValue).font(Theme.tableValue)
                    }
                    .padding(.vertical, 2)
                }
            }
            .padding(.top, 6)
        } label: {
            Text("All \(sensors.all.count) sensors").font(Theme.label)
        }
    }

    private var provenance: some View {
        Text("""
            Sensor data comes from the system management controller over IOKit. Apple \
            publishes no API for machine temperatures, fan speed or power draw, and does \
            not document the key names, so this is best-effort: Spectra reads every key the \
            controller advertises and shows only those returning a physically plausible \
            value. A different Mac will report a different set. Spectra never writes to the \
            controller, so it cannot change fan behaviour.
            """)
            .font(Theme.caption)
            .foregroundStyle(.tertiary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// Content Caching (AGENTS.md section 12).
struct CacheView: View {
    @State private var sample: Availability<ContentCacheSample> = .unavailable(.warmingUp)
    @State private var isLoading = true

    private let collector = ContentCacheCollector()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if isLoading {
                    ProgressView("Checking Content Caching…").padding()
                } else if let cache = sample.value {
                    content(cache)
                } else {
                    UnavailableCard(
                        title: "Content Caching is not enabled",
                        reason: (sample.reason?.displayText ?? "")
                            + "\n\nContent Caching stores Apple software updates and iCloud data locally so other devices on your network download them from this Mac instead of the internet. Turn it on in System Settings under General, then Sharing.",
                        symbol: "externaldrive.badge.icloud"
                    )
                }
                Button("Refresh") { load() }
                    .disabled(isLoading)
            }
            .padding(18)
        }
        .onAppear(perform: load)
    }

    private func load() {
        isLoading = true
        // The tool is a subprocess, so it runs off the main thread and only when asked.
        Task.detached {
            let result = ContentCacheCollector().sample()
            await MainActor.run {
                sample = result
                isLoading = false
            }
        }
    }

    private func content(_ cache: ContentCacheSample) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 8) {
                Image(systemName: cache.isActive ? "checkmark.circle.fill" : "pause.circle.fill")
                    .foregroundStyle(cache.isActive ? .green : .orange)
                Text(cache.isActive ? "Content Caching is active" : "Content Caching is enabled but inactive")
                    .font(.title3.weight(.medium))
            }

            LazyVGrid(columns: [GridItem(.adaptive(minimum: 168), spacing: 12)], spacing: 12) {
                MetricCard(title: "Data served", value: Format.bytes(cache.totalServed))
                MetricCard(title: "Served to clients", value: Format.bytes(cache.servedToClients))
                MetricCard(title: "Served to children", value: Format.bytes(cache.servedToChildren))
                MetricCard(title: "Served to peers", value: Format.bytes(cache.servedToPeers))
                MetricCard(title: "Stored from origin", value: Format.bytes(cache.servedFromOrigin))
                MetricCard(title: "Stored from parents", value: Format.bytes(cache.servedFromParents))
                MetricCard(title: "Stored from peers", value: Format.bytes(cache.servedFromPeers))
                MetricCard(title: "Data dropped", value: Format.bytes(cache.bytesDropped))
                MetricCard(title: "Data imported", value: Format.bytes(cache.bytesImported))
                MetricCard(title: "Cache used", value: Format.bytes(cache.cacheUsed))
                MetricCard(title: "Cache free", value: Format.bytes(cache.cacheFree))
                MetricCard(
                    title: "Cache limit",
                    value: cache.cacheLimit == 0 ? "Unlimited" : Format.bytes(cache.cacheLimit)
                )
            }

            if let since = cache.countingSince {
                Text("Totals counted since \(since).")
                    .font(Theme.caption)
                    .foregroundStyle(.tertiary)
            }
        }
    }
}
