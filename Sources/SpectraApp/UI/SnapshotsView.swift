import AppKit
import SwiftUI
import SpectraCore

/// Capture and compare snapshots (AGENTS.md sections 79, 80, 81).
struct SnapshotsView: View {
    @Environment(AppModel.self) private var model
    @State private var beforeID: UUID?
    @State private var afterID: UUID?

    private var snapshots: [SystemSnapshotRecord] { model.snapshots }

    private var comparison: SnapshotComparison? {
        guard let beforeID, let afterID, beforeID != afterID,
              let before = snapshots.first(where: { $0.id == beforeID }),
              let after = snapshots.first(where: { $0.id == afterID })
        else { return nil }
        // Always diff in chronological order, whichever way round they were picked.
        return before.capturedAt <= after.capturedAt
            ? SnapshotComparison(before: before, after: after)
            : SnapshotComparison(before: after, after: before)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                capture
                if snapshots.count >= 2 { picker }
                if let comparison {
                    systemChanges(comparison)
                    processChanges(comparison)
                } else if snapshots.count < 2 {
                    Text("""
                        Capture a snapshot before and after whatever you want to understand, \
                        then compare them. This is the fastest way to answer "what changed \
                        when my Mac got slow".
                        """)
                        .font(Theme.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(18)
        }
    }

    private var capture: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: "Snapshots")
            HStack(spacing: 10) {
                Button("Capture snapshot") { model.captureSnapshot() }
                    .controlSize(.large)
                    .disabled(model.system == nil)
                Text("\(snapshots.count) captured. Each one records the full process table, so Spectra keeps the ten most recent.")
                    .font(Theme.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(snapshots) { snapshot in
                HStack {
                    Text(snapshot.name).font(Theme.tableValue)
                    Text(snapshot.capturedAt.formatted(date: .omitted, time: .standard))
                        .font(Theme.caption)
                        .foregroundStyle(.tertiary)
                    Text("\(snapshot.processes.processes.count) processes")
                        .font(Theme.caption)
                        .foregroundStyle(.tertiary)
                    Spacer()
                    Button(role: .destructive) { model.deleteSnapshot(snapshot.id) } label: {
                        Image(systemName: "trash").font(.system(size: 10))
                    }
                    .buttonStyle(.borderless)
                }
            }
        }
    }

    private var picker: some View {
        HStack(spacing: 10) {
            Picker("Before", selection: $beforeID) {
                Text("Choose").tag(UUID?.none)
                ForEach(snapshots) { Text($0.name).tag(UUID?.some($0.id)) }
            }
            Picker("After", selection: $afterID) {
                Text("Choose").tag(UUID?.none)
                ForEach(snapshots) { Text($0.name).tag(UUID?.some($0.id)) }
            }
        }
    }

    private func systemChanges(_ comparison: SnapshotComparison) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: "Resource change")
            Text("\(Format.duration(comparison.elapsed)) between captures.")
                .font(Theme.caption)
                .foregroundStyle(.tertiary)
            ForEach(comparison.systemDeltas) { delta in
                HStack {
                    Text(delta.label).font(Theme.tableValue).frame(width: 130, alignment: .leading)
                    Text("\(delta.before) → \(delta.after)")
                        .font(Theme.tableValue)
                        .foregroundStyle(.secondary)
                    Spacer()
                    if let formatted = delta.formattedChange {
                        Text(formatted)
                            .font(Theme.tableValue)
                            .foregroundStyle((delta.change ?? 0) > 0 ? .orange : .green)
                    }
                }
            }
            if comparison.systemDeltas.isEmpty {
                Text("Nothing measurable changed.").font(Theme.caption).foregroundStyle(.tertiary)
            }
        }
    }

    private func processChanges(_ comparison: SnapshotComparison) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            if !comparison.changed.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    SectionHeader(title: "Largest process changes")
                    ForEach(comparison.changed.prefix(10)) { delta in
                        HStack {
                            Text(delta.name)
                                .font(Theme.tableValue)
                                .lineLimit(1)
                                .frame(width: 180, alignment: .leading)
                            Text(delta.summary)
                                .font(Theme.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                        }
                    }
                }
            }
            if !comparison.started.isEmpty {
                list("Started since the first snapshot", comparison.started)
            }
            if !comparison.exited.isEmpty {
                list("Exited since the first snapshot", comparison.exited)
            }
        }
    }

    private func list(_ title: String, _ processes: [ProcessSnapshot]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            SectionHeader(title: "\(title) (\(processes.count))")
            ForEach(processes.prefix(10)) { process in
                HStack {
                    Text(process.name).font(Theme.tableValue).lineLimit(1)
                    Text("PID \(process.pid)").font(Theme.caption).foregroundStyle(.tertiary)
                    Spacer()
                    Text(process.cpuPercent.value.map { Format.percent($0) } ?? "—")
                        .font(Theme.caption)
                        .foregroundStyle(.secondary)
                }
            }
            if processes.count > 10 {
                Text("and \(processes.count - 10) more")
                    .font(Theme.caption)
                    .foregroundStyle(.tertiary)
            }
        }
    }
}

/// Annotated history of notable changes (AGENTS.md section 82).
struct TimelineView: View {
    @Environment(AppModel.self) private var model
    @State private var selectedEvent: TimelineEvent?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                SectionHeader(
                    title: "Timeline",
                    help: """
                        A record of things that actually changed: memory pressure and thermal \
                        transitions, the CPU entering and leaving saturation, notable programs \
                        starting, wake boundaries, and alerts firing. Select an event to see the \
                        nearby evidence.

                        Only transitions are recorded. A metric sitting steady, however high, \
                        produces no entries, which is what keeps this readable.
                        """
                )
                if model.timeline.isEmpty {
                    Text("Nothing notable has happened since Spectra started.")
                        .font(Theme.caption)
                        .foregroundStyle(.secondary)
                }
                ForEach(model.timeline) { event in
                    Button {
                        selectedEvent = event
                    } label: {
                        HStack(alignment: .top, spacing: 10) {
                            Text(event.date.formatted(date: .omitted, time: .standard))
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(.tertiary)
                                .frame(width: 74, alignment: .leading)
                            Image(systemName: event.kind.symbol)
                                .font(.system(size: 11))
                                .foregroundStyle(color(event.severity))
                                .frame(width: 16)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(event.title)
                                    .font(Theme.tableValue)
                                    .fixedSize(horizontal: false, vertical: true)
                                if let detail = event.detail {
                                    Text(detail)
                                        .font(Theme.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                        }
                    }
                    .buttonStyle(.plain)
                    .contentShape(Rectangle())
                    .accessibilityLabel("Inspect timeline event: \(event.title)")
                    .padding(.vertical, 2)
                }
            }
            .padding(18)
        }
        .sheet(item: $selectedEvent) { event in
            TimelineInvestigationView(
                investigation: TimelineInvestigation(event: event, events: model.timeline),
                inspect: model.navigation.inspect
            )
        }
    }

    private func color(_ severity: TimelineEvent.Severity) -> Color {
        switch severity {
        case .info: .secondary
        case .notable: .orange
        case .serious: .red
        }
    }
}

private struct TimelineInvestigationView: View {
    let investigation: TimelineInvestigation
    let inspect: (ProcessIdentity) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Event context").font(.title3.weight(.semibold))
                    Text(investigation.event.title).font(Theme.tableValue)
                    Text(investigation.event.date.formatted(date: .abbreviated, time: .standard))
                        .font(Theme.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button { dismiss() } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Close event context")
            }
            Text("This shows measurements that occurred near the event. Timing can suggest a lead, but does not prove that one event caused another.")
                .font(Theme.caption)
                .foregroundStyle(.secondary)
            if let detail = investigation.event.detail {
                Text(detail).font(Theme.caption).foregroundStyle(.secondary)
            }
            if !investigation.event.relatedProcesses.isEmpty {
                SectionHeader(title: "Busy processes at this moment")
                ForEach(investigation.event.relatedProcesses) { process in
                    Button {
                        dismiss()
                        inspect(process.identity)
                    } label: {
                        HStack {
                            Text(process.name).font(Theme.tableValue)
                            Spacer()
                            if let cpu = process.cpuPercent {
                                Text(Format.percent(cpu)).font(Theme.caption).foregroundStyle(.secondary)
                            }
                            if let memory = process.memoryFootprint {
                                Text(Format.bytes(memory)).font(Theme.caption).foregroundStyle(.secondary)
                            }
                            Image(systemName: "chevron.right").font(Theme.caption).foregroundStyle(.tertiary)
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            nearbyEvents(title: "Before", events: investigation.preceding)
            nearbyEvents(title: "After", events: investigation.following)
            Spacer()
        }
        .padding(20)
        .frame(width: 520, height: 430)
    }

    @ViewBuilder
    private func nearbyEvents(title: String, events: [TimelineEvent]) -> some View {
        if !events.isEmpty {
            SectionHeader(title: title)
            ForEach(events) { event in
                HStack(spacing: 8) {
                    Text(event.date.formatted(date: .omitted, time: .standard))
                        .font(.system(size: 10, design: .monospaced)).foregroundStyle(.tertiary)
                    Image(systemName: event.kind.symbol).font(Theme.caption).foregroundStyle(.secondary)
                    Text(event.title).font(Theme.caption)
                    Spacer()
                }
            }
        }
    }
}

/// Runs the diagnostics Spectra is willing to run, and hands over the rest (section 54).
struct DiagnosticActionsView: View {
    @Environment(AppModel.self) private var model
    @State private var pending: DiagnosticAction?
    @State private var result: DiagnosticResult?
    @State private var isRunning = false

    private let runner = DiagnosticRunner()

    /// Sampling needs a target; the process table's selection is not visible here, so the
    /// busiest measurable process is offered as the default.
    private var suggested: ProcessSnapshot? { model.topProcesses(by: .cpu, limit: 1).first }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: "System diagnostics")
            ForEach(DiagnosticAction.allCases) { action in
                HStack(spacing: 10) {
                    Button(action.displayName) { pending = action }
                        .disabled(isRunning || (action.requiresProcess && suggested == nil))
                    Text(action.isRunnable
                         ? "Spectra can run this for you."
                         : "Needs administrator rights; Spectra will show you the command.")
                        .font(Theme.caption)
                        .foregroundStyle(.tertiary)
                    Spacer()
                }
            }
            if isRunning {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Sampling…").font(Theme.caption).foregroundStyle(.secondary)
                }
            }
        }
        .sheet(item: $pending) { action in
            DiagnosticConfirmationView(
                action: action,
                target: action.requiresProcess ? suggested : nil,
                command: runner.command(for: action, pid: suggested?.pid)
            ) { confirmed in
                pending = nil
                guard confirmed, action.isRunnable, let pid = suggested?.pid else { return }
                isRunning = true
                Task.detached {
                    let outcome = DiagnosticRunner().sampleProcess(pid: pid)
                    await MainActor.run {
                        result = outcome
                        isRunning = false
                    }
                }
            }
        }
        .sheet(item: $result) { outcome in
            DiagnosticResultView(result: outcome) { result = nil }
        }
    }
}

extension DiagnosticResult: Identifiable {
    public var id: String { action.rawValue + (savedTo?.path ?? "") + String(succeeded) }
}

private struct DiagnosticConfirmationView: View {
    let action: DiagnosticAction
    let target: ProcessSnapshot?
    let command: String?
    let completion: (Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(action.displayName).font(.title3.weight(.medium))
            Text(action.explanation)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if let target {
                Text("Target: \(target.name) (PID \(target.pid))")
                    .font(Theme.tableValue)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
            }

            if !action.isRunnable, let command {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Run this in Terminal:").font(Theme.caption).foregroundStyle(.secondary)
                    HStack {
                        Text(command)
                            .font(.system(size: 11, design: .monospaced))
                            .textSelection(.enabled)
                        Spacer()
                        Button("Copy") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(command, forType: .string)
                        }
                        .font(Theme.caption)
                    }
                    .padding(8)
                    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
                }
            }

            HStack {
                Spacer()
                Button(action.isRunnable ? "Cancel" : "Done") { completion(false) }
                    .keyboardShortcut(.cancelAction)
                if action.isRunnable {
                    Button("Run") { completion(true) }.keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(20)
        .frame(width: 460)
    }
}

private struct DiagnosticResultView: View {
    let result: DiagnosticResult
    let dismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: result.succeeded ? "checkmark.circle.fill" : "xmark.octagon.fill")
                    .foregroundStyle(result.succeeded ? .green : .red)
                Text(result.succeeded ? "\(result.action.displayName) complete" : "Could not run \(result.action.displayName)")
                    .font(.headline)
            }
            ScrollView {
                Text(result.output)
                    .font(.system(size: 10, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 300)
            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 6))

            HStack {
                if let url = result.savedTo {
                    Button("Reveal in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([url])
                    }
                    Button("Save a copy…") { save(url) }
                }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 620)
    }

    private func save(_ source: URL) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = source.lastPathComponent
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        try? FileManager.default.copyItem(at: source, to: destination)
    }
}
