import SwiftUI
import SpectraCore

struct ChartSeries: Identifiable {
    let id: String
    let points: [TimeSeriesPoint]
    let color: Color
    var filled = true
}

/// The textual scales shared by visible charts and their accessibility descriptions.
enum ChartAxisLabels {
    static func duration(_ window: TimeInterval) -> String {
        switch window {
        case ..<60:
            return "\(Int(window)) seconds"
        case ..<3_600:
            let minutes = Int(window / 60)
            return minutes == 1 ? "1 minute" : "\(minutes) minutes"
        default:
            let hours = Int(window / 3_600)
            return hours == 1 ? "1 hour" : "\(hours) hours"
        }
    }

    static func time(_ date: Date, for window: TimeInterval) -> String {
        date.formatted(date: .omitted, time: window < 300 ? .standard : .shortened)
    }
}

/// Produces complete VoiceOver descriptions for every plotted series.
enum ChartAccessibility {
    static func description(
        series: [ChartSeries], window: TimeInterval, yAxisTitle: String,
        format: (Double) -> String
    ) -> String {
        let summaries = series.compactMap { line -> String? in
            guard let latest = line.points.last else { return nil }
            let values = line.points.map(\.value)
            let peak = values.max() ?? 0
            let mean = values.reduce(0, +) / Double(values.count)
            return "\(line.id): current \(format(latest.value)), average \(format(mean)), peak \(format(peak))"
        }
        guard !summaries.isEmpty else { return "\(yAxisTitle) graph, no data yet" }
        return "\(yAxisTitle) graph over the last \(ChartAxisLabels.duration(window)). \(summaries.joined(separator: ". "))."
    }
}

/// Live metric graph drawn with `Canvas`.
///
/// Written directly rather than with Swift Charts because these graphs redraw as often as
/// ten times a second across several views at once; a retained-mode chart rebuilding
/// hundreds of marks per frame is the wrong shape for that, and Spectra has a hard budget
/// not to become the load it is meant to diagnose (section 83).
///
/// Hover reports exact values so nobody has to estimate from pixels (section 29).
struct MetricChart: View {
    let series: [ChartSeries]
    let window: TimeInterval
    /// Visible vertical-axis title, including the unit or denominator.
    let yAxisTitle: String
    /// Fixed upper bound, or nil to autoscale to the data.
    var fixedMaximum: Double?
    var minimumMaximum: Double = 1
    let format: (Double) -> String
    var showsAxis = true
    var height: CGFloat = 120

    @State private var hoverLocation: CGPoint?

    private var now: Date { series.flatMap(\.points).map(\.time).max() ?? Date() }

    private var upperBound: Double {
        if let fixedMaximum { return fixedMaximum }
        let peak = series.flatMap(\.points).map(\.peak).max() ?? 0
        // Round up to a clean-ish number so the axis label is not noise.
        let padded = peak * 1.15
        return Swift.max(minimumMaximum, padded)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            if showsAxis {
                Text(yAxisTitle)
                    .font(Theme.caption)
                    .foregroundStyle(.secondary)
                HStack(spacing: 6) {
                    yAxis
                    chart
                }
                xAxis
                legend
            } else {
                chart
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityDescription)
    }

    private var chart: some View {
        GeometryReader { geometry in
            ZStack(alignment: .topLeading) {
                Canvas { context, size in
                    draw(in: &context, size: size)
                }
                if let hoverLocation, let readout = readout(at: hoverLocation, width: geometry.size.width) {
                    crosshair(readout: readout, in: geometry.size)
                }
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let location): hoverLocation = location
                case .ended: hoverLocation = nil
                }
            }
        }
        .frame(height: height)
        .background(Color.primary.opacity(0.03))
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }

    private var yAxis: some View {
        VStack(alignment: .trailing) {
            Text(format(upperBound))
            Spacer()
            Text(format(upperBound / 2))
            Spacer()
            Text(format(0))
        }
        .font(Theme.caption.monospacedDigit())
        .foregroundStyle(.tertiary)
        .frame(width: 64, height: height, alignment: .trailing)
        .accessibilityHidden(true)
    }

    private var xAxis: some View {
        HStack {
            Text(ChartAxisLabels.time(now.addingTimeInterval(-window), for: window))
            Spacer()
            Text(ChartAxisLabels.time(now.addingTimeInterval(-window / 2), for: window))
            Spacer()
            Text("Now")
        }
        .font(Theme.caption.monospacedDigit())
        .foregroundStyle(.tertiary)
        .padding(.leading, 70)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private var legend: some View {
        if series.count > 1 {
            HStack(spacing: 10) {
                ForEach(series) { line in
                    HStack(spacing: 4) {
                        Circle().fill(line.color).frame(width: 7, height: 7)
                        Text(line.id)
                    }
                }
            }
            .font(Theme.caption)
            .foregroundStyle(.secondary)
            .accessibilityHidden(true)
        }
    }

    /// Graphs are unusable with VoiceOver unless they describe themselves (section 64).
    private var accessibilityDescription: String {
        ChartAccessibility.description(
            series: series,
            window: window,
            yAxisTitle: yAxisTitle,
            format: format
        )
    }

    // MARK: - Drawing

    private func x(for time: Date, width: CGFloat) -> CGFloat {
        let age = now.timeIntervalSince(time)
        let fraction = 1 - (age / window)
        return width * CGFloat(Swift.max(0, Swift.min(1, fraction)))
    }

    private func y(for value: Double, height: CGFloat) -> CGFloat {
        let fraction = upperBound > 0 ? value / upperBound : 0
        return height * (1 - CGFloat(Swift.max(0, Swift.min(1, fraction))))
    }

    private func draw(in context: inout GraphicsContext, size: CGSize) {
        for fraction in [0.0, 0.5, 1.0] {
            var grid = Path()
            let lineY = size.height * fraction
            grid.move(to: CGPoint(x: 0, y: lineY))
            grid.addLine(to: CGPoint(x: size.width, y: lineY))
            context.stroke(grid, with: .color(Theme.gridLine), lineWidth: 0.5)
        }

        for line in series {
            let visible = ChartPointReducer.reduce(
                line.points.filter { now.timeIntervalSince($0.time) <= window },
                maximumCount: Swift.max(32, Int(size.width.rounded(.up)) * 2)
            )
            guard visible.count > 1 else { continue }

            var path = Path()
            var first = true
            for point in visible {
                let position = CGPoint(
                    x: x(for: point.time, width: size.width),
                    y: y(for: point.value, height: size.height)
                )
                if first {
                    path.move(to: position)
                    first = false
                } else {
                    path.addLine(to: position)
                }
            }

            if line.filled, let start = visible.first, let end = visible.last {
                var fill = path
                fill.addLine(to: CGPoint(x: x(for: end.time, width: size.width), y: size.height))
                fill.addLine(to: CGPoint(x: x(for: start.time, width: size.width), y: size.height))
                fill.closeSubpath()
                context.fill(
                    fill,
                    with: .linearGradient(
                        Gradient(colors: [line.color.opacity(0.28), line.color.opacity(0.02)]),
                        startPoint: .zero,
                        endPoint: CGPoint(x: 0, y: size.height)
                    )
                )
            }
            context.stroke(path, with: .color(line.color), lineWidth: 1.5)
        }
    }

    // MARK: - Hover readout

    private struct Readout {
        let time: Date
        let entries: [(String, Double, Color)]
        let x: CGFloat
    }

    private func readout(at location: CGPoint, width: CGFloat) -> Readout? {
        guard let reference = series.first(where: { !$0.points.isEmpty }) else { return nil }
        let visible = reference.points.filter { now.timeIntervalSince($0.time) <= window }
        guard !visible.isEmpty else { return nil }

        let nearest = visible.min {
            abs(x(for: $0.time, width: width) - location.x)
                < abs(x(for: $1.time, width: width) - location.x)
        }
        guard let nearest else { return nil }

        var entries: [(String, Double, Color)] = []
        for line in series {
            let match = line.points.min {
                abs($0.time.timeIntervalSince(nearest.time))
                    < abs($1.time.timeIntervalSince(nearest.time))
            }
            if let match { entries.append((line.id, match.value, line.color)) }
        }
        return Readout(time: nearest.time, entries: entries, x: x(for: nearest.time, width: width))
    }

    @ViewBuilder
    private func crosshair(readout: Readout, in size: CGSize) -> some View {
        Rectangle()
            .fill(Color.secondary.opacity(0.35))
            .frame(width: 1)
            .offset(x: readout.x)

        VStack(alignment: .leading, spacing: 2) {
            Text(readout.time.formatted(date: .omitted, time: .standard))
                .font(Theme.caption)
                .foregroundStyle(.secondary)
            ForEach(readout.entries, id: \.0) { entry in
                HStack(spacing: 4) {
                    Circle().fill(entry.2).frame(width: 5, height: 5)
                    Text(entry.0).font(Theme.caption).foregroundStyle(.secondary)
                    Text(format(entry.1)).font(Theme.caption.monospacedDigit())
                }
            }
        }
        .padding(6)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 5))
        .fixedSize()
        // Flip the tooltip to the left near the right edge so it stays on screen.
        .offset(x: Swift.min(readout.x + 8, Swift.max(0, size.width - 130)), y: 6)
        .allowsHitTesting(false)
    }
}

/// Reduces a long line to screen-scale extrema while preserving the first and last point.
/// Canvas cannot draw detail narrower than a pixel, so this avoids building paths that are
/// visually identical to a much smaller representation.
enum ChartPointReducer {
    static func reduce(_ points: [TimeSeriesPoint], maximumCount: Int) -> [TimeSeriesPoint] {
        guard points.count > maximumCount, maximumCount >= 4 else { return points }

        let interior = Array(points.dropFirst().dropLast())
        let bucketCount = Swift.max(1, (maximumCount - 2) / 2)
        let bucketWidth = Int(ceil(Double(interior.count) / Double(bucketCount)))
        var reduced = [points[0]]
        reduced.reserveCapacity(maximumCount)

        var start = 0
        while start < interior.count {
            let end = Swift.min(start + bucketWidth, interior.count)
            let bucket = interior[start..<end]
            guard let low = bucket.min(by: { $0.value < $1.value }),
                  let high = bucket.max(by: { $0.value < $1.value }) else { break }
            if low.time <= high.time {
                reduced.append(low)
                if high.time != low.time { reduced.append(high) }
            } else {
                reduced.append(high)
                reduced.append(low)
            }
            start = end
        }
        reduced.append(points[points.count - 1])
        return reduced
    }
}

/// Compact inline graph for table rows, the menu bar panel and the overlay.
struct Sparkline: View {
    let points: [TimeSeriesPoint]
    var color: Color = .accentColor
    var fixedMaximum: Double?
    var accessibilityLabel: String?

    var body: some View {
        Canvas { context, size in
            guard points.count > 1 else { return }
            let maximum = fixedMaximum ?? Swift.max(points.map(\.value).max() ?? 1, 0.0001)
            let step = size.width / CGFloat(points.count - 1)

            var path = Path()
            for (index, point) in points.enumerated() {
                let position = CGPoint(
                    x: CGFloat(index) * step,
                    y: size.height * (1 - CGFloat(Swift.min(1, point.value / maximum)))
                )
                index == 0 ? path.move(to: position) : path.addLine(to: position)
            }
            context.stroke(path, with: .color(color), lineWidth: 1.2)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel ?? "Trend graph")
        .accessibilityHidden(accessibilityLabel == nil)
    }
}

/// Unicode block sparkline, for the menu bar where only text can be drawn.
enum TextSparkline {
    private static let blocks = ["▁", "▂", "▃", "▄", "▅", "▆", "▇", "█"]

    static func render(_ values: [Double], maximum: Double? = nil, width: Int = 8) -> String {
        guard !values.isEmpty else { return "" }
        let recent = Array(values.suffix(width))
        let peak = maximum ?? Swift.max(recent.max() ?? 1, 0.0001)
        return recent.map { value in
            let fraction = Swift.max(0, Swift.min(1, value / peak))
            let index = Int((fraction * Double(blocks.count - 1)).rounded())
            return blocks[index]
        }.joined()
    }
}
