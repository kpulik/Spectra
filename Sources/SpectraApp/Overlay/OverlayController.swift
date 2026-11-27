import AppKit
import Observation
import SwiftUI
import SpectraCore
import UniformTypeIdentifiers

enum OverlaySnapEdge: Hashable {
    case leading, trailing, top, bottom

    var label: String {
        switch self {
        case .leading: "Left edge"
        case .trailing: "Right edge"
        case .top: "Top edge"
        case .bottom: "Bottom edge"
        }
    }
}

struct OverlaySnapResult: Equatable {
    let frame: CGRect
    let edges: Set<OverlaySnapEdge>
}

/// Pure geometry keeps edge snapping and resize clamping independently testable.
enum OverlayGeometry {
    static let snapDistance: CGFloat = 12

    static func snappedFrame(_ frame: CGRect, in visibleFrame: CGRect) -> OverlaySnapResult {
        var frame = frame
        var edges: Set<OverlaySnapEdge> = []

        if abs(frame.minX - visibleFrame.minX) <= snapDistance {
            frame.origin.x = visibleFrame.minX
            edges.insert(.leading)
        } else if abs(frame.maxX - visibleFrame.maxX) <= snapDistance {
            frame.origin.x = visibleFrame.maxX - frame.width
            edges.insert(.trailing)
        }
        if abs(frame.maxY - visibleFrame.maxY) <= snapDistance {
            frame.origin.y = visibleFrame.maxY - frame.height
            edges.insert(.top)
        } else if abs(frame.minY - visibleFrame.minY) <= snapDistance {
            frame.origin.y = visibleFrame.minY
            edges.insert(.bottom)
        }

        return OverlaySnapResult(frame: frame, edges: edges)
    }

    static func resizedFrame(
        from start: CGRect, translation: CGSize, minimum: CGSize, maximum: CGSize
    ) -> CGRect {
        let width = min(max(start.width + translation.width, minimum.width), maximum.width)
        let height = min(max(start.height + translation.height, minimum.height), maximum.height)
        return CGRect(x: start.minX, y: start.maxY - height, width: width, height: height)
    }
}

enum OverlayItemOrder {
    static func moving(_ items: [MetricItem], id: UUID, before target: UUID) -> [MetricItem] {
        guard id != target,
              let source = items.firstIndex(where: { $0.id == id }),
              let destination = items.firstIndex(where: { $0.id == target }) else { return items }
        var result = items
        let moved = result.remove(at: source)
        let insertion = source < destination ? destination - 1 : destination
        result.insert(moved, at: insertion)
        return result
    }
}

/// Always-on-top desktop overlay (AGENTS.md sections 2C, 24, 26, 87).
///
/// A real `NSPanel`, not a full-screen borderless window pretending to be one. The
/// `.nonactivatingPanel` style is the point: monitoring must not steal focus from whatever
/// the user is actually working in, so the panel never becomes key.
final class OverlayPanel: NSPanel {
    init(contentRect: NSRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.nonactivatingPanel, .borderless, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        isFloatingPanel = true
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true
        isMovableByWindowBackground = true
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        // Visible on every Space, and alongside full-screen apps.
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        isRestorable = false
    }

    // Keeping the panel from becoming key is what stops it stealing the user's focus.
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor
@Observable
final class OverlayController: NSObject, NSWindowDelegate {
    private var panel: OverlayPanel?
    private var hostingView: NSHostingView<AnyView>?
    private let model: AppModel
    private var screenObserver: NSObjectProtocol?
    /// Layout signature of the last fit, so the panel only re-fits on structural changes.
    private var lastLayoutSignature: String?
    private var resizeStartFrame: NSRect?
    private var isApplyingSnap = false
    private(set) var snapGuides: Set<OverlaySnapEdge> = []

    private static let defaultSize = NSSize(width: 260, height: 130)
    private static let minimumSize = NSSize(width: 150, height: 44)
    private static let maximumSize = NSSize(width: 640, height: 900)

    init(model: AppModel) {
        self.model = model
        super.init()
        observeScreenChanges()
    }

    func setVisible(_ visible: Bool) {
        visible ? show() : hide()
    }

    /// Re-applies preferences that can change while the overlay is on screen.
    func applyPreferences() {
        guard let panel else { return }
        let preferences = model.preferences.values

        // Re-fit only when the structure changes: layout mode, metric set, corner radius.
        // Live values never alter the layout, so this stays quiet between mode switches.
        let signature = "\(preferences.overlayLayout.rawValue)|"
            + preferences.overlayItems
                .map {
                    "\($0.metric.rawValue).\($0.style.rawValue).\($0.showLabel).\($0.graphWidth.rawValue)"
                }
                .joined(separator: ",")
            + "|\(Int(preferences.overlayCornerRadius))"
        if signature != lastLayoutSignature {
            lastLayoutSignature = signature
            // The SwiftUI tree needs a pass to reflect the new preferences first.
            DispatchQueue.main.async { [weak self] in self?.resizeToFitContent() }
        }
        panel.alphaValue = preferences.overlayOpacity
        panel.level = preferences.overlayAlwaysOnTop ? .floating : .normal
        // Click-through lets the desktop and apps behind receive the mouse (section 26).
        panel.ignoresMouseEvents = model.isOverlayEditing ? false : preferences.overlayClickThrough
        panel.isMovableByWindowBackground = model.isOverlayEditing || !preferences.overlayClickThrough
        if !model.isOverlayEditing { snapGuides = [] }
    }

    private func show() {
        if panel == nil {
            let frame = savedFrame() ?? defaultFrame()
            let panel = OverlayPanel(contentRect: frame)
            let hosting = NSHostingView(
                rootView: AnyView(OverlayView().environment(model).environment(self))
            )
            // Let the hosting view report the size SwiftUI actually needs, so `fittingSize`
            // reflects the content rather than whatever the panel was last set to.
            hosting.sizingOptions = [.intrinsicContentSize]
            panel.contentView = hosting
            self.hostingView = hosting
            self.panel = panel
            panel.delegate = self
            panel.setFrame(frame, display: true)
            resizeToFitContent()
        }
        applyPreferences()
        panel?.orderFrontRegardless()
    }

    /// Resizes the panel to whatever the current layout needs.
    ///
    /// The overlay previously kept whatever size it was last given, so switching between
    /// compact and expanded, or turning metrics on and off, left content clipped or a large
    /// empty margin. Growth is anchored to the **top-left**, because the panel usually sits
    /// near a screen corner and growing downward from where the user put it is what looks
    /// stationary.
    ///
    /// This runs on structural changes only, not on every sample: values are rendered with
    /// monospaced digits and fixed-width columns, so live numbers do not change the layout,
    /// and re-fitting continuously would fight a user who has dragged the edge.
    func resizeToFitContent() {
        guard let panel, let hostingView else { return }
        panel.layoutIfNeeded()

        var target = hostingView.fittingSize
        // fittingSize can momentarily report zero before the first layout pass.
        guard target.width > 1, target.height > 1 else { return }
        target.width = Swift.min(Swift.max(target.width, Self.minimumSize.width), Self.maximumSize.width)
        target.height = Swift.min(Swift.max(target.height, Self.minimumSize.height), Self.maximumSize.height)

        let current = panel.frame
        guard abs(current.width - target.width) > 1 || abs(current.height - target.height) > 1
        else { return }

        let topLeft = CGPoint(x: current.minX, y: current.maxY)
        panel.setFrame(
            NSRect(x: topLeft.x, y: topLeft.y - target.height, width: target.width, height: target.height),
            display: true
        )
        saveFrame()
    }

    func beginOverlayResize() {
        resizeStartFrame = panel?.frame
    }

    func resizeOverlay(by translation: CGSize) {
        guard let panel, let resizeStartFrame else { return }
        let frame = OverlayGeometry.resizedFrame(
            from: resizeStartFrame,
            translation: translation,
            minimum: Self.minimumSize,
            maximum: Self.maximumSize
        )
        panel.setFrame(frame, display: true)
    }

    func endOverlayResize() {
        resizeStartFrame = nil
        saveFrame()
    }

    private func hide() {
        saveFrame()
        panel?.orderOut(nil)
        panel = nil
    }

    // MARK: - Frame persistence (sections 24, 88)

    func saveFrame() {
        guard let panel else { return }
        let frame = panel.frame
        model.preferences.values.overlayFrame = [
            frame.origin.x, frame.origin.y, frame.size.width, frame.size.height,
        ]
    }

    private func savedFrame() -> NSRect? {
        guard let values = model.preferences.values.overlayFrame, values.count == 4 else {
            return nil
        }
        let frame = NSRect(x: values[0], y: values[1], width: values[2], height: values[3])
        // A saved frame can point at a display that no longer exists; falling back to the
        // primary screen beats restoring the overlay somewhere invisible (section 87).
        guard NSScreen.screens.contains(where: { $0.visibleFrame.intersects(frame) }) else {
            return nil
        }
        return frame
    }

    private func defaultFrame() -> NSRect {
        let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        return NSRect(
            x: screen.maxX - Self.defaultSize.width - 24,
            y: screen.maxY - Self.defaultSize.height - 24,
            width: Self.defaultSize.width,
            height: Self.defaultSize.height
        )
    }

    /// Displays can be unplugged while the overlay is showing; recover rather than leave
    /// it stranded off-screen.
    private func observeScreenChanges() {
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, let panel = self.panel else { return }
                let stillVisible = NSScreen.screens.contains {
                    $0.visibleFrame.intersects(panel.frame)
                }
                if !stillVisible {
                    panel.setFrame(self.defaultFrame(), display: true)
                    self.saveFrame()
                }
            }
        }
    }

    func windowDidMove(_ notification: Notification) {
        guard model.isOverlayEditing, !isApplyingSnap, resizeStartFrame == nil,
              let panel, let screen = panel.screen ?? NSScreen.main else { return }
        let result = OverlayGeometry.snappedFrame(panel.frame, in: screen.visibleFrame)
        snapGuides = result.edges
        if result.frame != panel.frame {
            isApplyingSnap = true
            panel.setFrame(result.frame, display: true)
            isApplyingSnap = false
        }
        saveFrame()
    }
}

/// Overlay content.
///
/// Every configured metric is drawn in whichever style the user picked - value, graph, or
/// both - and the panel resizes itself to whatever that adds up to. Compact keeps each
/// metric to one line; expanded gives each one a labelled block.
struct OverlayView: View {
    @Environment(AppModel.self) private var model
    @Environment(OverlayController.self) private var controller
    @State private var draggedItemID: UUID?
    @State private var isResizing = false

    private var preferences: Preferences { model.preferences.values }
    private var items: [MetricItem] { preferences.overlayItems }
    private var isEditing: Bool { model.isOverlayEditing }

    /// Fixed content widths keep the overlay's size a function of *which* metrics are
    /// shown and how, not of the digits currently in them.
    fileprivate static let contentWidth: CGFloat = 168
    fileprivate static let compactValueWidth: CGFloat = 118

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if isEditing { editingToolbar }
            if items.isEmpty {
                Text("No metrics selected")
                    .font(Theme.caption)
                    .foregroundStyle(.secondary)
            } else if preferences.overlayLayout == .compact {
                compact
            } else {
                expanded
            }
        }
        .padding(10)
        // Sizes to its content instead of filling the panel, which is what lets the
        // controller ask SwiftUI how big the overlay actually needs to be.
        .fixedSize()
        .background(.ultraThinMaterial)
        .clipShape(RoundedRectangle(cornerRadius: preferences.overlayCornerRadius))
        .overlay(
            RoundedRectangle(cornerRadius: preferences.overlayCornerRadius)
                .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5)
        )
        .overlay { editGuides }
        .overlay(alignment: .bottomTrailing) {
            if isEditing { resizeHandle }
        }
    }

    private var compact: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(items) { item in
                let reading = reading(for: item)
                overlayItem(item) {
                    HStack(spacing: 6) {
                        if item.showLabel {
                            Text(reading.label)
                                .font(Theme.caption)
                                .foregroundStyle(.secondary)
                                .frame(width: 42, alignment: .leading)
                        }
                        if item.style.showsValue {
                            // Fixed width with monospaced digits: a value going from 9 to 10
                            // must not change the panel's size.
                            Text(reading.text)
                                .font(Theme.metricFont(size: 12, weight: .medium))
                                .frame(width: Self.compactValueWidth, alignment: .leading)
                                .lineLimit(1)
                        }
                        if item.style.showsGraph {
                            Sparkline(
                                points: reading.history,
                                fixedMaximum: reading.graphMaximum,
                                accessibilityLabel: "\(item.metric.displayName) trend. Current value: \(reading.text)."
                            )
                                .frame(width: item.graphWidth.overlayCompactPoints, height: 14)
                        }
                    }
                }
            }
        }
    }

    private var expanded: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(items) { item in
                let reading = reading(for: item)
                let contentWidth = expandedWidth(for: item)
                overlayItem(item) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(item.showLabel ? item.metric.displayName : "")
                                .font(Theme.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            Spacer(minLength: 4)
                            if item.style.showsValue {
                                Text(reading.text)
                                    .font(Theme.metricFont(size: 12, weight: .medium))
                                    .lineLimit(1)
                            }
                        }
                        .frame(width: contentWidth)

                        if item.style.showsGraph {
                            if let fraction = reading.fraction {
                                // A metric with a natural full scale reads better as a bar.
                                ZStack(alignment: .leading) {
                                    Capsule()
                                        .fill(Color.primary.opacity(0.12))
                                        .frame(width: contentWidth, height: 4)
                                    Capsule()
                                        .fill(Theme.loadColor(fraction))
                                        .frame(width: contentWidth * fraction, height: 4)
                                }
                            } else {
                                Sparkline(
                                    points: reading.history,
                                    fixedMaximum: reading.graphMaximum,
                                    accessibilityLabel: "\(item.metric.displayName) trend. Current value: \(reading.text)."
                                )
                                    .frame(width: contentWidth, height: 16)
                            }
                        }
                    }
                }
            }
            if let summary = model.topProcessSummary,
               items.contains(where: { $0.metric == .topProcess }) == false {
                Text("Top: \(summary)")
                    .font(Theme.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .frame(width: maximumExpandedWidth, alignment: .leading)
            }
        }
    }

    private func reading(for item: MetricItem) -> MetricReading {
        MetricResolver.reading(
            for: item.metric, model: model, window: preferences.graphWindowSeconds
        )
    }

    private func expandedWidth(for item: MetricItem) -> CGFloat {
        item.style.showsGraph ? item.graphWidth.overlayExpandedPoints : Self.contentWidth
    }

    private var maximumExpandedWidth: CGFloat {
        items.map { expandedWidth(for: $0) }.max() ?? Self.contentWidth
    }

    private var editingToolbar: some View {
        HStack(spacing: 6) {
            Label("Editing", systemImage: "slider.horizontal.3")
                .font(Theme.caption.weight(.semibold))
                .foregroundStyle(Color.accentColor)
            if !controller.snapGuides.isEmpty {
                Text(controller.snapGuides.map(\.label).sorted().joined(separator: " + "))
                    .font(Theme.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            Menu {
                ForEach(MetricKind.allCases) { metric in
                    Button(metric.displayName) { add(metric) }
                }
            } label: {
                Label("Add metric", systemImage: "plus")
            }
            .font(Theme.caption)
            Button("Done") { model.isOverlayEditing = false }
                .font(Theme.caption)
        }
        .padding(.bottom, 2)
    }

    @ViewBuilder
    private func overlayItem<Content: View>(
        _ item: MetricItem, @ViewBuilder content: () -> Content
    ) -> some View {
        if isEditing {
            content()
                .padding(5)
                .padding(.trailing, 58)
                .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
                .overlay(alignment: .topTrailing) { itemControls(item) }
                .contentShape(RoundedRectangle(cornerRadius: 6))
                .onDrag {
                    draggedItemID = item.id
                    return NSItemProvider(object: item.id.uuidString as NSString)
                }
                .onDrop(
                    of: [UTType.text],
                    delegate: OverlayItemDropDelegate(
                        target: item.id,
                        draggedItemID: $draggedItemID,
                        move: move
                    )
                )
        } else {
            content()
        }
    }

    private func itemControls(_ item: MetricItem) -> some View {
        HStack(spacing: 1) {
            Button { move(item.id, before: previousID(of: item)) } label: {
                Image(systemName: "arrow.up")
            }
            .disabled(previousID(of: item) == nil)
            .accessibilityLabel("Move \(item.metric.displayName) up")
            Button { moveDown(item.id) } label: {
                Image(systemName: "arrow.down")
            }
            .disabled(nextID(of: item) == nil)
            .accessibilityLabel("Move \(item.metric.displayName) down")
            Button(role: .destructive) { remove(item.id) } label: {
                Image(systemName: "trash")
            }
            .accessibilityLabel("Remove \(item.metric.displayName)")
        }
        .font(.system(size: 9, weight: .semibold))
        .buttonStyle(.borderless)
        .padding(3)
        .background(.regularMaterial, in: Capsule())
        .help("Reorder or remove this metric")
    }

    private var editGuides: some View {
        ZStack {
            if isEditing {
                RoundedRectangle(cornerRadius: preferences.overlayCornerRadius)
                    .strokeBorder(Color.accentColor.opacity(0.75), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                if controller.snapGuides.contains(.leading) {
                    Rectangle().fill(Color.accentColor).frame(width: 2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if controller.snapGuides.contains(.trailing) {
                    Rectangle().fill(Color.accentColor).frame(width: 2)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
                if controller.snapGuides.contains(.top) {
                    Rectangle().fill(Color.accentColor).frame(height: 2)
                        .frame(maxHeight: .infinity, alignment: .top)
                }
                if controller.snapGuides.contains(.bottom) {
                    Rectangle().fill(Color.accentColor).frame(height: 2)
                        .frame(maxHeight: .infinity, alignment: .bottom)
                }
            }
        }
        .allowsHitTesting(false)
    }

    private var resizeHandle: some View {
        Image(systemName: "arrow.down.right.and.arrow.up.left")
            .font(.system(size: 9, weight: .bold))
            .foregroundStyle(Color.accentColor)
            .padding(6)
            .background(.regularMaterial, in: Circle())
            .padding(4)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        if !isResizing {
                            isResizing = true
                            controller.beginOverlayResize()
                        }
                        controller.resizeOverlay(by: value.translation)
                    }
                    .onEnded { _ in
                        controller.endOverlayResize()
                        isResizing = false
                    }
            )
            .help("Drag to resize overlay")
            .accessibilityLabel("Resize overlay")
    }

    private func add(_ metric: MetricKind) {
        model.preferences.values.overlayItems.append(MetricItem(metric: metric, style: .valueAndGraph))
    }

    private func remove(_ id: UUID) {
        model.preferences.values.overlayItems.removeAll { $0.id == id }
    }

    private func move(_ id: UUID, before target: UUID?) {
        guard let target else { return }
        model.preferences.values.overlayItems = OverlayItemOrder.moving(
            model.preferences.values.overlayItems, id: id, before: target
        )
    }

    private func moveDown(_ id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id }), index + 1 < items.count else {
            return
        }
        model.preferences.values.overlayItems.swapAt(index, index + 1)
    }

    private func previousID(of item: MetricItem) -> UUID? {
        guard let index = items.firstIndex(where: { $0.id == item.id }), index > 0 else { return nil }
        return items[index - 1].id
    }

    private func nextID(of item: MetricItem) -> UUID? {
        guard let index = items.firstIndex(where: { $0.id == item.id }), index + 1 < items.count else {
            return nil
        }
        return items[index + 1].id
    }
}

private struct OverlayItemDropDelegate: DropDelegate {
    let target: UUID
    @Binding var draggedItemID: UUID?
    let move: (UUID, UUID?) -> Void

    func dropEntered(info: DropInfo) {
        guard let draggedItemID, draggedItemID != target else { return }
        move(draggedItemID, target)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        draggedItemID = nil
        return true
    }
}
