import AppKit
import SwiftUI
import SpectraCore

/// Process inspector (AGENTS.md sections 17, 42, 52, 71, 78).
struct ProcessDetailView: View {
    let process: ProcessSnapshot
    let requestAction: (PendingAction) -> Void
    let close: () -> Void

    @Environment(AppModel.self) private var model

    private var plain: Bool { model.preferences.values.languageMode == .plain }
    private var vocab: Vocabulary { model.vocabulary }
    private var assessment: SafetyAssessment { model.assessment(for: process) }
    private var explanation: ProcessExplanation { model.explanation(for: process) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                liveGraphs
                facts
                canIQuitThis
                whatIsThis
                relationships
                actions
            }
            .padding(16)
        }
        .onAppear { model.trackedIdentity = process.identity }
        .onChange(of: process.identity) { _, new in model.trackedIdentity = new }
        .onDisappear {
            if model.trackedIdentity == process.identity { model.trackedIdentity = nil }
        }
    }

    // MARK: - Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(process.name)
                        .font(.title3.weight(.medium))
                        .lineLimit(2)
                    HStack(spacing: 6) {
                        Text("\(vocab.label(.pid)) \(process.pid)")
                            .font(Theme.caption)
                            .foregroundStyle(.secondary)
                        Text(process.state.rawValue)
                            .font(Theme.caption)
                            .foregroundStyle(.secondary)
                        if process.isRestricted {
                            Text("Restricted")
                                .font(Theme.caption)
                                .foregroundStyle(.orange)
                        }
                    }
                }
                Spacer(minLength: 4)
                Button(action: close) {
                    Image(systemName: "xmark.circle.fill")
                }
                .buttonStyle(.borderless)
                .help("Close process inspector")
                .accessibilityLabel("Close process inspector")
            }
            Button("Ask Spectra") { model.askSpectraAbout(process) }
                .buttonStyle(.bordered)
                .help("Ask the read-only assistant about this process")
        }
    }

    // MARK: - Live mini dashboard (section 78)

    private var liveGraphs: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: "Live")
            LazyVGrid(
                columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible())], spacing: 12
            ) {
                miniGraph(
                    "CPU",
                    points: model.trackedCPU.points(over: 120),
                    current: process.cpuPercent.value.map { Format.percent($0) }
                        ?? process.cpuPercent.reason?.shortText ?? "—",
                    color: .accentColor
                )
                miniGraph(
                    "Memory",
                    points: model.trackedMemory.points(over: 120),
                    current: process.memoryFootprint.value.map { Format.bytes($0) }
                        ?? process.memoryFootprint.reason?.shortText ?? "—",
                    color: .orange
                )
                miniGraph(
                    "Disk I/O",
                    points: model.trackedDisk.points(over: 120),
                    current: combinedRate(
                        incoming: process.diskReadRate.value,
                        outgoing: process.diskWriteRate.value,
                        unavailable: process.diskReadRate.reason?.shortText
                            ?? process.diskWriteRate.reason?.shortText
                    ),
                    color: .mint
                )
                miniGraph(
                    "Network",
                    points: model.trackedNetwork.points(over: 120),
                    current: combinedRate(
                        incoming: process.networkInRate.value,
                        outgoing: process.networkOutRate.value,
                        unavailable: process.networkInRate.reason?.shortText
                            ?? process.networkOutRate.reason?.shortText
                    ),
                    color: .cyan
                )
                miniGraph(
                    "Energy score",
                    points: model.trackedEnergy.points(over: 120),
                    current: process.energy.value.map { String(format: "%.1f", $0.score) }
                        ?? process.energy.reason?.shortText ?? "—",
                    color: .yellow
                )
            }
            Text("Disk I/O and Network combine both directions. Energy score is Spectra's relative estimate, not Apple's Energy Impact.")
                .font(Theme.caption)
                .foregroundStyle(.tertiary)
        }
    }

    private func combinedRate(incoming: Double?, outgoing: Double?, unavailable: String?) -> String {
        guard let incoming, let outgoing else { return unavailable ?? "—" }
        return Format.byteRate(incoming + outgoing)
    }

    private func miniGraph(
        _ title: String, points: [TimeSeriesPoint], current: String, color: Color
    ) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(Theme.caption).foregroundStyle(.tertiary)
            Text(current).font(Theme.metricFont(size: 14, weight: .medium))
            Sparkline(
                points: points,
                color: color,
                accessibilityLabel: "\(title) trend. Current value: \(current)."
            )
                .frame(height: 26)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(9)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 7))
    }

    // MARK: - Facts

    private var facts: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: "Details")
            VStack(spacing: 0) {
                fact(vocab.label(.user), process.userName ?? String(process.uid))
                fact(vocab.label(.threads), process.threadCount.value.map(String.init)
                    ?? process.threadCount.reason?.shortText ?? "—")
                fact(vocab.label(.cpuTime), process.cpuTimeSeconds.value.map { Format.cpuTime($0) }
                    ?? process.cpuTimeSeconds.reason?.shortText ?? "—")
                fact(vocab.label(.footprint), process.memoryFootprint.value.map { Format.bytes($0) }
                    ?? process.memoryFootprint.reason?.shortText ?? "—",
                     detail: process.memoryFootprint.value.map { Format.exactBytes($0) })
                fact(vocab.label(.residentSize), process.residentSize.value.map { Format.bytes($0) }
                    ?? process.residentSize.reason?.shortText ?? "—")
                fact("Started", process.identity.startDate.formatted(date: .abbreviated, time: .standard))
                fact("Running for", Format.duration(Date().timeIntervalSince(process.identity.startDate)))
                fact("Architecture", process.architecture ?? "Unknown")
                fact(vocab.label(.bundleIdentifier), process.bundleIdentifier ?? "—")
                fact(vocab.label(.executable), process.executablePath ?? "—", monospaced: true)
                fact(plain ? "Background service" : "System process",
                     process.isRoot || !process.isApplication ? "Yes" : "No")
            }
        }
    }

    private func fact(
        _ label: String, _ value: String, detail: String? = nil, monospaced: Bool = false
    ) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(label)
                .font(Theme.caption)
                .foregroundStyle(.secondary)
                .frame(width: 118, alignment: .leading)
            Text(value)
                .font(monospaced ? .system(size: 10, design: .monospaced) : Theme.tableValue)
                .textSelection(.enabled)
                .lineLimit(monospaced ? 3 : 2)
                .help(detail ?? value)
            Spacer(minLength: 0)
        }
        .padding(.vertical, 3)
    }

    // MARK: - Can I quit this? (section 42)

    private var canIQuitThis: some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionHeader(title: "Can I quit this?")
            HStack(spacing: 6) {
                Image(systemName: safetySymbol)
                    .foregroundStyle(Theme.safetyColor(assessment.level))
                Text(assessment.level.displayName)
                    .font(.callout.weight(.medium))
                Text("(\(assessment.confidence.displayName))")
                    .font(Theme.caption)
                    .foregroundStyle(.tertiary)
            }
            ForEach(assessment.reasons, id: \.self) { reason in
                Text("• \(reason)")
                    .font(Theme.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(assessment.consequence)
                .font(Theme.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 2)
            if assessment.restartsAutomatically {
                Text("macOS will most likely restart this automatically.")
                    .font(Theme.caption)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            Theme.safetyColor(assessment.level).opacity(0.08),
            in: RoundedRectangle(cornerRadius: 8)
        )
    }

    private var safetySymbol: String {
        switch assessment.level {
        case .safeToClose, .usuallySafe: "checkmark.circle.fill"
        case .useCaution: "exclamationmark.triangle.fill"
        case .systemProcess: "gearshape.fill"
        case .criticalSystemProcess: "exclamationmark.octagon.fill"
        case .unknown: "questionmark.circle.fill"
        }
    }

    // MARK: - Explanation (sections 17, 18, 71)

    private var whatIsThis: some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionHeader(title: plain ? "In plain English" : "What is this?")
            if plain {
                labelled("What it does", explanation.plainWhatItDoes)
                labelled("Should you quit it?", explanation.plainShouldYouQuit)
                labelled("What could happen", explanation.plainWhatHappens)
            } else {
                Text(explanation.technicalDescription)
                    .font(Theme.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 4) {
                Text("Confidence: \(explanation.confidence.displayName)")
                    .font(Theme.caption)
                    .foregroundStyle(.tertiary)
                InfoTip(
                    title: "Explanation confidence",
                    message: """
                        Known: the process is publicly documented, usually by a manual page.
                        Likely: the description is inferred from the bundle, path and owner.
                        Unknown: Spectra could not determine the purpose and will not guess.
                        """
                )
            }
        }
    }

    private func labelled(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title).font(Theme.caption).foregroundStyle(.tertiary)
            Text(text)
                .font(Theme.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - Hierarchy (section 16)

    private var relationships: some View {
        let parent = model.processes.processes.first { $0.pid == process.parentPID }
        let children = model.processes.processes.filter { $0.parentPID == process.pid }
        return VStack(alignment: .leading, spacing: 6) {
            SectionHeader(title: "Relationships")
            fact(vocab.label(.parentPID), parent.map { "\($0.name) (PID \($0.pid))" } ?? "PID \(process.parentPID)")
            if children.isEmpty {
                fact("Children", "None")
            } else {
                fact("Children", "\(children.count)")
                ForEach(children.prefix(8)) { child in
                    Text("• \(child.name) (PID \(child.pid))")
                        .font(Theme.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                if children.count > 8 {
                    Text("• and \(children.count - 8) more")
                        .font(Theme.caption)
                        .foregroundStyle(.tertiary)
                }
            }
        }
    }

    // MARK: - Actions

    private var actions: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: "Actions")
            HStack(spacing: 8) {
                Button("Quit") {
                    requestAction(PendingAction(process: process, signal: .terminate))
                }
                Button("Force Quit") {
                    requestAction(PendingAction(process: process, signal: .kill))
                }
                .tint(.red)
            }
            if model.preferences.values.expertMode {
                // Advanced signals are hidden entirely in Safe Mode (section 75).
                DisclosureGroup("Advanced signals") {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(ProcessSignal.allCases.filter { !$0.isBasic }) { signal in
                            HStack {
                                Button(signal.name) {
                                    requestAction(PendingAction(process: process, signal: signal))
                                }
                                .font(Theme.caption)
                                Text(plain ? signal.plainDescription : signal.technicalDescription)
                                    .font(Theme.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                            }
                        }
                    }
                    .padding(.top, 4)
                }
                .font(Theme.caption)
            } else {
                Text("Turn on Expert Mode in Settings to send other Unix signals.")
                    .font(Theme.caption)
                    .foregroundStyle(.tertiary)
            }
        }
    }
}
