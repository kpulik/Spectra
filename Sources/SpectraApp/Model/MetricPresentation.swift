import SwiftUI
import SpectraCore

/// How one metric is drawn on a compact surface.
enum MetricDisplayStyle: String, Codable, CaseIterable, Identifiable {
    case value, graph, valueAndGraph

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .value: "Value only"
        case .graph: "Graph only"
        case .valueAndGraph: "Value and graph"
        }
    }

    var showsValue: Bool { self != .graph }
    var showsGraph: Bool { self != .value }
}

/// How wide a graph is drawn.
enum GraphWidth: String, Codable, CaseIterable, Identifiable {
    case narrow, standard, wide

    var id: String { rawValue }
    var displayName: String { rawValue.capitalized }

    var points: CGFloat {
        switch self {
        case .narrow: 22
        case .standard: 34
        case .wide: 56
        }
    }

    var overlayCompactPoints: CGFloat {
        switch self {
        case .narrow: 36
        case .standard: 54
        case .wide: 90
        }
    }

    var overlayExpandedPoints: CGFloat {
        switch self {
        case .narrow: 132
        case .standard: 168
        case .wide: 240
        }
    }
}

/// One configured entry on the menu bar or the overlay.
///
/// Decoding is written by hand rather than synthesised so that adding a field in a later
/// version cannot fail to decode preferences saved by an earlier one. Synthesised
/// `Codable` throws on a missing key, which would take the whole `Preferences` blob down
/// with it and silently reset every setting the user had chosen.
struct MetricItem: Codable, Identifiable, Equatable, Hashable {
    var id: UUID
    var metric: MetricKind
    var style: MetricDisplayStyle
    /// Whether to prefix the short label, for example "CPU 24%" rather than "24%".
    var showLabel: Bool
    var graphWidth: GraphWidth

    init(
        id: UUID = UUID(), metric: MetricKind,
        style: MetricDisplayStyle = .value, showLabel: Bool = true,
        graphWidth: GraphWidth = .standard
    ) {
        self.id = id
        self.metric = metric
        self.style = style
        self.showLabel = showLabel
        self.graphWidth = graphWidth
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        metric = try container.decodeIfPresent(MetricKind.self, forKey: .metric) ?? .cpu
        style = try container.decodeIfPresent(MetricDisplayStyle.self, forKey: .style) ?? .value
        showLabel = try container.decodeIfPresent(Bool.self, forKey: .showLabel) ?? true
        graphWidth = try container.decodeIfPresent(GraphWidth.self, forKey: .graphWidth) ?? .standard
    }
}

/// Whether the menu bar shows one combined item or one item per metric.
enum MenuBarMode: String, Codable, CaseIterable, Identifiable {
    case combined, separate

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .combined: "One combined item"
        case .separate: "A separate item for each"
        }
    }

    var explanation: String {
        switch self {
        case .combined:
            "Everything sits in a single menu bar item. Uses the least space."
        case .separate:
            "Each metric gets its own menu bar item, so they can be dragged apart and reordered with Command-drag like any other."
        }
    }
}

/// A resolved metric, ready to draw.
struct MetricReading {
    let label: String
    let text: String
    /// 0...1 where the metric has a natural full scale, for bars.
    let fraction: Double?
    let history: [TimeSeriesPoint]
    /// Upper bound for graphs with a fixed scale, such as percentages.
    let graphMaximum: Double?
    let isAvailable: Bool
}

/// Resolves any `MetricKind` against the current snapshot.
///
/// The menu bar and the overlay previously each carried their own copy of this switch,
/// which meant a metric added to one surface silently went missing from the other. There
/// is one implementation now and both read from it.
@MainActor
enum MetricResolver {

    static func reading(
        for metric: MetricKind, model: AppModel, window: TimeInterval = 60
    ) -> MetricReading {
        let system = model.system
        let sensors = system?.sensors.value

        func make(
            _ text: String?, fraction: Double? = nil,
            history key: TimeSeriesStore.Key? = nil, graphMaximum: Double? = nil
        ) -> MetricReading {
            MetricReading(
                label: metric.shortLabel,
                text: text ?? "—",
                fraction: fraction,
                history: key.map { model.history.points($0, over: window) } ?? [],
                graphMaximum: graphMaximum,
                isAvailable: text != nil
            )
        }

        switch metric {
        case .cpu:
            let busy = system?.cpu.value?.total.busy
            return make(busy.map { Format.percentFraction($0) },
                        fraction: busy, history: .cpuTotal, graphMaximum: 100)
        case .memory:
            let fraction = system?.memory.usedFraction
            return make(fraction.map { Format.percentFraction($0) },
                        fraction: fraction, history: .memoryUsed, graphMaximum: 100)
        case .memoryPressure:
            let level = system?.memory.pressureLevel.value
            return make(level?.displayName,
                        fraction: level.map { Double($0.severity) / 2 },
                        history: .memoryPressure, graphMaximum: 2)
        case .gpu:
            let value = system?.gpu.value?.deviceUtilization.value
            return make(value.map { Format.percent($0) },
                        fraction: value.map { $0 / 100 },
                        history: .gpuUtilisation, graphMaximum: 100)
        case .networkIn:
            return make(system?.network.value.map { Format.byteRate($0.bytesInRate) },
                        history: .networkIn)
        case .networkOut:
            return make(system?.network.value.map { Format.byteRate($0.bytesOutRate) },
                        history: .networkOut)
        case .networkTotal:
            return make(system?.network.value.map {
                Format.byteRate($0.bytesInRate + $0.bytesOutRate)
            }, history: .networkTotal)
        case .diskRead:
            return make(system?.disk.value.map { Format.byteRate($0.readRate) },
                        history: .diskRead)
        case .diskWrite:
            return make(system?.disk.value.map { Format.byteRate($0.writeRate) },
                        history: .diskWrite)
        case .diskTotal:
            return make(system?.disk.value.map {
                Format.byteRate($0.readRate + $0.writeRate)
            }, history: .diskTotal)
        case .thermal:
            return make(system?.thermal.state.displayName)
        case .battery:
            let percent = system?.power.value?.percentage.value
            return make(percent.map { Format.percent($0) }, fraction: percent.map { $0 / 100 })
        case .batteryTime:
            guard let power = system?.power.value else { return make(nil) }
            if let minutes = power.timeToEmptyMinutes.value {
                return make(Format.duration(Double(minutes) * 60))
            }
            if let minutes = power.timeToFullMinutes.value {
                return make(Format.duration(Double(minutes) * 60) + " to full")
            }
            return make(power.source == .acPower ? "On adapter" : nil)
        case .systemPower:
            let watts = sensors?.systemPower.value
            return make(watts.map { String(format: "%.1f W", $0) },
                        history: .systemPower)
        case .cpuTemperature:
            let value = sensors?.cpuTemperature.value
            return make(value.map { String(format: "%.0f °C", $0) },
                        history: .cpuTemperature)
        case .gpuTemperature:
            let value = sensors?.gpuTemperature.value
            return make(value.map { String(format: "%.0f °C", $0) },
                        history: .gpuTemperature)
        case .fanSpeed:
            let fastest = sensors?.fans.map(\.actual).max()
            return make(fastest.map { String(format: "%.0f RPM", $0) },
                        fraction: sensors?.fans.compactMap(\.fraction).max(),
                        history: .fanSpeed)
        case .swapUsed:
            return make(system?.swap.value.map { Format.bytes($0.used) }, history: .swapUsed)
        case .topProcess:
            return make(model.topProcessSummary)
        }
    }
}
