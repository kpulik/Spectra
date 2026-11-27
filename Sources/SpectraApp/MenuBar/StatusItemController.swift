import AppKit
import SwiftUI
import SpectraCore

/// Menu bar presence (AGENTS.md sections 2B and 37).
///
/// Supports both shapes people actually want: one combined item that packs everything into
/// the least space, or a **separate status item per metric**, which macOS then lets the
/// user Command-drag into whatever order they like alongside their other menu bar icons.
///
/// Content is rebuilt on a timer rather than by observing the model, because the menu bar
/// only needs to change at human-readable speed; redrawing at the sampling rate would burn
/// CPU on text nobody can read that fast.
@MainActor
final class StatusItemController {
    /// Combined mode uses the single entry keyed by `combinedKey`.
    private var items: [String: NSStatusItem] = [:]
    private var popover: NSPopover?
    private var timer: Timer?
    private let model: AppModel

    private static let combinedKey = "combined"

    init(model: AppModel) {
        self.model = model
    }

    func setVisible(_ visible: Bool) {
        visible ? install() : removeAll()
    }

    private func install() {
        if popover == nil {
            let popover = NSPopover()
            popover.behavior = .transient
            let controller = NSHostingController(rootView: MonitorPanelView().environment(model))
            // Let SwiftUI decide the panel size rather than pinning it, so a taller or
            // shorter panel is not clipped or padded.
            controller.sizingOptions = [.preferredContentSize]
            popover.contentViewController = controller
            self.popover = popover
        }
        if timer == nil {
            let timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.refresh() }
            }
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        }
        refresh()
    }

    private func removeAll() {
        timer?.invalidate()
        timer = nil
        for item in items.values { NSStatusBar.system.removeStatusItem(item) }
        items.removeAll()
        popover = nil
    }

    /// Creates or reuses a status item for a key, so reconciling does not tear down and
    /// rebuild items every second (which would make them jump around the menu bar).
    private func item(for key: String) -> NSStatusItem {
        if let existing = items[key] { return existing }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.target = self
        item.button?.action = #selector(togglePopover(_:))
        items[key] = item
        return item
    }

    @objc private func togglePopover(_ sender: Any?) {
        guard let popover else { return }
        // Anchor on whichever item was actually clicked.
        let button = (sender as? NSStatusBarButton)
            ?? items.values.compactMap(\.button).first
        guard let button else { return }

        if popover.isShown {
            popover.performClose(nil)
        } else {
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
        }
    }

    private func refresh() {
        let preferences = model.preferences.values
        let configured = preferences.menuBarItems.isEmpty
            ? [MetricItem(metric: .cpu)]
            : preferences.menuBarItems

        switch preferences.menuBarMode {
        case .combined:
            // Drop any per-metric items left over from the other mode.
            reconcile(keeping: [Self.combinedKey])
            apply(segments: configured.map(segment(for:)), to: item(for: Self.combinedKey))

        case .separate:
            reconcile(keeping: configured.map(\.id.uuidString))
            for configuration in configured {
                apply(
                    segments: [segment(for: configuration)],
                    to: item(for: configuration.id.uuidString)
                )
            }
        }
    }

    /// Removes status items no longer in the configuration.
    private func reconcile(keeping keys: [String]) {
        let wanted = Set(keys)
        for (key, item) in items where !wanted.contains(key) {
            NSStatusBar.system.removeStatusItem(item)
            items.removeValue(forKey: key)
        }
    }

    private func segment(for configuration: MetricItem) -> MenuBarSegment {
        let reading = MetricResolver.reading(
            for: configuration.metric, model: model,
            window: model.preferences.values.graphWindowSeconds
        )
        return MenuBarSegment(
            label: configuration.showLabel ? reading.label : nil,
            text: configuration.style.showsValue ? reading.text : nil,
            points: reading.history,
            graphMaximum: reading.graphMaximum,
            showsGraph: configuration.style.showsGraph,
            graphWidth: configuration.graphWidth.points,
            accessibilityLabel: configuration.metric.displayName
        )
    }

    private func apply(segments: [MenuBarSegment], to item: NSStatusItem) {
        guard let button = item.button else { return }
        if MenuBarRenderer.isTextOnly(segments) {
            button.image = nil
            button.attributedTitle = MenuBarRenderer.attributedTitle(for: segments)
        } else {
            // A status item cannot mix a title and custom drawing, so the whole thing
            // becomes one image.
            button.attributedTitle = NSAttributedString(string: "")
            button.image = MenuBarRenderer.image(for: segments)
            button.imagePosition = .imageOnly
        }
        let summary = segments.map { segment in
            let name = segment.accessibilityLabel ?? segment.label ?? "Metric"
            let value = segment.text ?? "No current value"
            return segment.showsGraph ? "\(name): \(value), live trend" : "\(name): \(value)"
        }.joined(separator: ". ")
        button.toolTip = summary
        button.setAccessibilityLabel(summary)
    }
}

/// The compact panel shown when a menu bar item is clicked.
///
/// Sizes itself to its content: the hosting controller reports a preferred content size, so
/// a panel showing two metrics is short and one showing eight is tall, without either being
/// clipped.
struct MonitorPanelView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    private var items: [MetricItem] {
        let configured = model.preferences.values.menuBarItems
        return configured.isEmpty ? [MetricItem(metric: .cpu)] : configured
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Spectra").font(.headline)
                Spacer()
                if let usage = model.selfUsage {
                    Text("self \(Format.percent(usage.cpuPercent))")
                        .font(Theme.caption)
                        .foregroundStyle(.tertiary)
                }
            }

            if model.system == nil {
                Text("Collecting first samples…")
                    .font(Theme.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(items) { item in
                    row(for: item)
                }
            }

            if !model.activeAlerts.isEmpty {
                Divider()
                ForEach(model.activeAlerts.prefix(3)) { alert in
                    Label(alert.message, systemImage: "bell.badge.fill")
                        .font(Theme.caption)
                        .foregroundStyle(.orange)
                        .lineLimit(2)
                }
            }

            Divider()

            VStack(alignment: .leading, spacing: 4) {
                Text("Top processes").font(Theme.caption).foregroundStyle(.tertiary)
                ForEach(model.topProcesses(by: .cpu, limit: 4)) { process in
                    HStack {
                        Text(process.name).font(Theme.tableValue).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Text(process.cpuPercent.value.map { Format.percent($0) } ?? "—")
                            .font(Theme.tableValue)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Divider()

            HStack {
                Button("Open Spectra") {
                    NSApp.activate(ignoringOtherApps: true)
                    openWindow(id: "main")
                }
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }
            }
            .font(Theme.caption)
        }
        .padding(14)
        .frame(width: 300)
    }

    private func row(for item: MetricItem) -> some View {
        let reading = MetricResolver.reading(
            for: item.metric, model: model,
            window: model.preferences.values.graphWindowSeconds
        )
        return VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(item.metric.displayName).font(Theme.caption).foregroundStyle(.secondary)
                Spacer()
                Text(reading.text).font(Theme.metricFont(size: 12, weight: .medium))
            }
            if item.style.showsGraph, reading.history.count > 1 {
                Sparkline(
                    points: reading.history,
                    fixedMaximum: reading.graphMaximum,
                    accessibilityLabel: "\(item.metric.displayName) trend. Current value: \(reading.text)."
                )
                    .frame(height: 18)
            }
        }
    }
}
