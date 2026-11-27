import AppKit
import SpectraCore

/// One metric's worth of menu bar content.
struct MenuBarSegment {
    let label: String?
    let text: String?
    let points: [TimeSeriesPoint]
    let graphMaximum: Double?
    let showsGraph: Bool
    var graphWidth: CGFloat = MenuBarRenderer.graphWidth
    /// Full, stable metric name for a graph-only status item and VoiceOver.
    var accessibilityLabel: String? = nil
}

/// Draws menu bar content.
///
/// Two rendering paths on purpose. When nothing needs a graph the content is an
/// `NSAttributedString`, which the menu bar draws as crisp native text that respects the
/// user's font settings and reads correctly to VoiceOver. When any segment wants a graph
/// the whole item becomes one template `NSImage`, because a status item cannot mix a title
/// and arbitrary drawing.
///
/// Template images are the reason the graphs look right in both light and dark menu bars:
/// macOS recolours them to match, so nothing here hardcodes a colour.
enum MenuBarRenderer {

    static let height: CGFloat = 18
    static let graphWidth: CGFloat = 34
    static let segmentSpacing: CGFloat = 10
    static let innerSpacing: CGFloat = 4

    private static var valueFont: NSFont {
        .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
    }
    private static var labelFont: NSFont {
        .systemFont(ofSize: 9, weight: .medium)
    }

    /// True when the segments can be drawn as text.
    static func isTextOnly(_ segments: [MenuBarSegment]) -> Bool {
        !segments.contains { $0.showsGraph }
    }

    static func attributedTitle(for segments: [MenuBarSegment]) -> NSAttributedString {
        let result = NSMutableAttributedString()
        for (index, segment) in segments.enumerated() {
            if index > 0 {
                result.append(NSAttributedString(string: "  "))
            }
            if let label = segment.label {
                result.append(
                    NSAttributedString(
                        string: label + " ",
                        attributes: [.font: labelFont, .foregroundColor: NSColor.secondaryLabelColor]
                    )
                )
            }
            result.append(
                NSAttributedString(string: segment.text ?? "—", attributes: [.font: valueFont])
            )
        }
        return result
    }

    /// Renders segments into a template image sized exactly to its content.
    ///
    /// The width is computed from the measured text, so a configuration with four metrics
    /// and graphs claims exactly the space it needs and no more; nothing is clipped and no
    /// empty gap is left behind.
    static func image(for segments: [MenuBarSegment]) -> NSImage? {
        guard !segments.isEmpty else { return nil }

        // Measure first so the image is exactly the right size.
        var widths: [(label: CGFloat, value: CGFloat, graph: CGFloat, total: CGFloat)] = []
        for segment in segments {
            let labelWidth = segment.label.map {
                ($0 as NSString).size(withAttributes: [.font: labelFont]).width + innerSpacing
            } ?? 0
            let valueWidth = segment.text.map {
                ($0 as NSString).size(withAttributes: [.font: valueFont]).width
            } ?? 0
            let graph = segment.showsGraph
                ? segment.graphWidth + (valueWidth > 0 ? innerSpacing : 0) : 0
            widths.append((labelWidth, valueWidth, graph, labelWidth + valueWidth + graph))
        }

        let totalWidth = widths.reduce(0) { $0 + $1.total }
            + segmentSpacing * CGFloat(max(0, segments.count - 1))
        guard totalWidth > 1 else { return nil }

        let image = NSImage(size: NSSize(width: ceil(totalWidth), height: height))
        image.lockFocus()
        defer { image.unlockFocus() }

        var x: CGFloat = 0
        for (segment, width) in zip(segments, widths) {
            if let label = segment.label {
                draw(label, font: labelFont, at: x, alpha: 0.65)
                x += width.label
            }
            if let text = segment.text {
                draw(text, font: valueFont, at: x, alpha: 1)
                x += width.value + (segment.showsGraph ? innerSpacing : 0)
            }
            if segment.showsGraph {
                drawGraph(
                    segment.points, maximum: segment.graphMaximum,
                    in: NSRect(x: x, y: 2, width: segment.graphWidth, height: height - 5)
                )
                x += segment.graphWidth
            }
            x += segmentSpacing
        }
        // Template so macOS recolours it for light and dark menu bars.
        image.isTemplate = true
        return image
    }

    private static func draw(_ text: String, font: NSFont, at x: CGFloat, alpha: CGFloat) {
        let size = (text as NSString).size(withAttributes: [.font: font])
        (text as NSString).draw(
            at: NSPoint(x: x, y: (height - size.height) / 2),
            withAttributes: [
                .font: font,
                .foregroundColor: NSColor.black.withAlphaComponent(alpha),
            ]
        )
    }

    private static func drawGraph(
        _ points: [TimeSeriesPoint], maximum: Double?, in rect: NSRect
    ) {
        guard points.count > 1 else {
            // A flat baseline is honest about having no history yet; an empty space would
            // look like a rendering fault.
            let baseline = NSBezierPath()
            baseline.move(to: NSPoint(x: rect.minX, y: rect.minY))
            baseline.line(to: NSPoint(x: rect.maxX, y: rect.minY))
            NSColor.black.withAlphaComponent(0.25).setStroke()
            baseline.lineWidth = 1
            baseline.stroke()
            return
        }

        let values = points.map(\.value)
        let scale = max(maximum ?? (values.max() ?? 1), 0.0001)
        let step = rect.width / CGFloat(points.count - 1)

        let line = NSBezierPath()
        let fill = NSBezierPath()
        fill.move(to: NSPoint(x: rect.minX, y: rect.minY))
        for (index, value) in values.enumerated() {
            let fraction = CGFloat(max(0, min(1, value / scale)))
            let point = NSPoint(x: rect.minX + CGFloat(index) * step, y: rect.minY + rect.height * fraction)
            index == 0 ? line.move(to: point) : line.line(to: point)
            fill.line(to: point)
        }
        fill.line(to: NSPoint(x: rect.maxX, y: rect.minY))
        fill.close()

        NSColor.black.withAlphaComponent(0.25).setFill()
        fill.fill()
        NSColor.black.setStroke()
        line.lineWidth = 1
        line.lineJoinStyle = .round
        line.stroke()
    }
}
