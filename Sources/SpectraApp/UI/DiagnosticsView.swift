import AppKit
import SwiftUI
import UniformTypeIdentifiers
import SpectraCore

/// Guided diagnostics, permissions and export (AGENTS.md sections 41, 53, 56, 73).
struct DiagnosticsView: View {
    @Environment(AppModel.self) private var model
    @State private var findings: [Finding] = []
    @State private var hasRun = false
    @State private var exportFormat: Exporter.Format = .csv
    @State private var exportPrivacy: Exporter.ProcessPrivacy = .redacted
    @State private var exportPreview: ExportPreview?
    @State private var exportError: String?

    private let detector = BottleneckDetector()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                slowMode
                if hasRun { results }
                DiagnosticActionsView()
                WakeAssertionsView()
                AnomaliesView()
                BaselineStatusRow()
                AlertHistoryList()
                permissions
                export
                overhead
            }
            .padding(18)
        }
        .sheet(item: $exportPreview) { preview in
            ExportReviewView(preview: preview) {
                exportPreview = nil
            } save: {
                exportPreview = nil
                save(preview.contents, suggestedName: preview.name)
            }
        }
    }

    // MARK: - "Why is my Mac slow?" (section 41)

    private var slowMode: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: "Guided diagnosis")
            HStack(spacing: 10) {
                Button("My Mac feels slow") {
                    findings = detector.analyse(
                        system: model.system,
                        processes: model.processes,
                        cpuHistory: model.history.points(.cpuTotal, over: 120)
                    )
                    hasRun = true
                }
                .controlSize(.large)
                Text("Examines CPU, memory pressure, swap, disk and thermal state, then reports what the evidence supports.")
                    .font(Theme.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var results: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: "Most likely causes")
            ForEach(findings) { finding in
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(finding.title).font(.callout.weight(.medium))
                        Text(finding.confidence.rawValue)
                            .font(Theme.caption)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(color(finding.confidence).opacity(0.15), in: Capsule())
                            .foregroundStyle(color(finding.confidence))
                    }
                    ForEach(finding.evidence, id: \.self) { line in
                        Text("• \(line)")
                            .font(Theme.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let recommendation = finding.recommendation {
                        Text(recommendation)
                            .font(Theme.caption)
                            .foregroundStyle(.primary)
                            .padding(.top, 2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
            }
            Text("Spectra does not claim certainty. Findings are ranked by how strongly the measurements support them.")
                .font(Theme.caption)
                .foregroundStyle(.tertiary)
        }
    }

    private func color(_ confidence: Finding.Confidence) -> Color {
        switch confidence {
        case .likely: .red
        case .possible: .orange
        case .noEvidence: .secondary
        }
    }

    // MARK: - Permission centre (section 56)

    private var permissions: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: "Permissions")
            permissionRow(
                "Process information",
                status: model.processes.restrictedCount > 0 ? "Partial" : "Available",
                detail: model.processes.restrictedCount > 0
                    ? "\(model.processes.restrictedCount) of \(model.processes.processes.count) processes do not report resource usage. macOS restricts this for processes owned by other users, which in practice means all root-owned system processes."
                    : "All listed processes report resource usage."
            )
            permissionRow(
                "Administrator authorization", status: "Not required",
                detail: "Spectra runs unprivileged. Terminating processes owned by other users will be refused by macOS."
            )
            permissionRow("Accessibility", status: "Not required", detail: "Spectra does not control other applications.")
            permissionRow("Full Disk Access", status: "Not required", detail: "Spectra reads process metadata only.")
            permissionRow("Screen Recording", status: "Not required", detail: "Spectra does not capture the screen.")
        }
    }

    private func permissionRow(_ title: String, status: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title).font(Theme.tableValue)
                Spacer()
                Text(status)
                    .font(Theme.caption)
                    .foregroundStyle(status == "Available" ? .green : .secondary)
            }
            Text(detail)
                .font(Theme.caption)
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 3)
    }

    // MARK: - Export (section 53)

    private var export: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: "Export")
            Picker("Process details", selection: $exportPrivacy) {
                ForEach(Exporter.ProcessPrivacy.allCases) { Text($0.displayName).tag($0) }
            }
            .frame(maxWidth: 360)
            HStack(spacing: 10) {
                Picker("Format", selection: $exportFormat) {
                    ForEach(Exporter.Format.allCases) { Text($0.displayName).tag($0) }
                }
                .frame(width: 200)
                Button("Export process table…") { exportProcesses() }
                Button("Export system snapshot…") { exportSystem() }
            }
            Text(exportPrivacy == .redacted
                 ? "Process names, usernames, bundle identifiers, executable paths, and machine branding are removed. PIDs, timestamps, and measured values remain. Review before sharing."
                 : "Includes identifying process details. These can reveal applications, usernames, and private paths. Review before sharing.")
                .font(Theme.caption)
                .foregroundStyle(.tertiary)
            if let exportError { Text(exportError).font(Theme.caption).foregroundStyle(.orange) }
        }
    }

    private func exportProcesses() {
        let contents = Exporter.processes(model.processes, format: exportFormat, privacy: exportPrivacy)
        exportPreview = ExportPreview(name: "spectra-processes.\(exportFormat.fileExtension)", contents: contents)
    }

    private func exportSystem() {
        guard let system = model.system else { return }
        exportPreview = ExportPreview(
            name: "spectra-snapshot.txt", contents: Exporter.system(system, privacy: exportPrivacy)
        )
    }

    private func save(_ contents: String, suggestedName: String) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = suggestedName
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try contents.write(to: url, atomically: true, encoding: .utf8)
            exportError = nil
        } catch { exportError = "Export failed: \(error.localizedDescription)" }
    }

    // MARK: - Spectra's own cost (section 30)

    @ViewBuilder
    private var overhead: some View {
        if let usage = model.selfUsage {
            VStack(alignment: .leading, spacing: 8) {
                SectionHeader(title: "Monitor overhead")
                HStack(spacing: 20) {
                    labelled("CPU", Format.percent(usage.cpuPercent))
                    labelled("Memory", Format.bytes(usage.memoryFootprint))
                    labelled("Threads", String(usage.threadCount))
                    labelled("Process enumeration",
                             "\(String(format: "%.1f", model.processes.collectionDuration * 1000)) ms")
                }
                if model.preferences.values.pollingPreset.warnsAboutOverhead {
                    Label(
                        "Sampling faster than twice a second measurably increases Spectra's own CPU use. Apple documents the same effect for Activity Monitor.",
                        systemImage: "exclamationmark.triangle"
                    )
                    .font(Theme.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func labelled(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(Theme.caption).foregroundStyle(.secondary)
            Text(value).font(Theme.tableValue)
        }
    }
}

struct ExportPreview: Identifiable {
    let id = UUID()
    let name: String
    let contents: String
}

/// One final local review step between generated diagnostics and a save panel.
struct ExportReviewView: View {
    let preview: ExportPreview
    let cancel: () -> Void
    let save: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Review export").font(.title2)
            Text("Only this displayed content will be saved. No upload is performed.")
                .font(Theme.caption).foregroundStyle(.secondary)
            ScrollView([.horizontal, .vertical]) {
                Text(preview.contents).font(.system(size: 11, design: .monospaced))
                    .textSelection(.enabled)
            }
            HStack {
                Button("Cancel", action: cancel).keyboardShortcut(.cancelAction)
                Spacer()
                Button("Save…", action: save)
            }
        }
        .padding(20)
        .frame(width: 600, height: 450)
        .accessibilityIdentifier("exportReview")
    }
}
