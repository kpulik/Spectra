import AppKit
import SwiftUI
import SpectraCore

/// The process table (AGENTS.md sections 13, 14, 15, 47, 49).
///
/// Uses SwiftUI's `Table`, which supplies sorting, multi-select, keyboard navigation and
/// user-reorderable/hideable columns natively via `TableColumnCustomization`, persisted
/// under a customization ID so layouts survive relaunch.
struct ProcessListView: View {
    @Environment(AppModel.self) private var model

    @State private var searchText = ""
    @State private var filter: ProcessFilter = .all
    @State private var sortOrder = [KeyPathComparator(\ProcessRow.cpuSort, order: .reverse)]
    @State private var selection = Set<ProcessIdentity>()
    @State private var columnCustomization = TableColumnCustomization<ProcessRow>()
    @State private var pendingAction: PendingAction?
    @State private var actionResult: ActionResult?
    @State private var expandedNodes = Set<ProcessIdentity>()

    private var vocab: Vocabulary { model.vocabulary }
    private var currentUID: uid_t { getuid() }

    private var rows: [ProcessRow] {
        let query = ProcessQuery(searchText)
        let rules = model.preferences.values.processRules
        let matching = model.processes.processes
            .filter { filter.matches($0, currentUID: currentUID) }
            .filter { query.isEmpty || query.matches($0) }
        // Sorting first, then pinning, so favourites stay on top whatever the sort is.
        let sorted = matching
            .map { ProcessRow(snapshot: $0, assessment: model.assessment(for: $0)) }
            .sorted(using: sortOrder)
        let visible = model.preferences.values.showIgnoredProcesses
            ? sorted
            : sorted.filter { !rules.isIgnored($0.snapshot) }
        guard !rules.favourites.isEmpty else { return visible }
        return visible.filter { rules.isFavourite($0.snapshot) }
            + visible.filter { !rules.isFavourite($0.snapshot) }
    }

    private var selectedProcess: ProcessSnapshot? {
        guard let identity = selection.first else { return nil }
        return model.processes.processes.first { $0.identity == identity }
    }

    var body: some View {
        HSplitView {
            // The hierarchy is a genuinely different presentation, not a sort order, so it
            // gets its own view rather than being forced into the flat table.
            if filter.isHierarchical { tree } else { table }
            if let selectedProcess {
                ProcessDetailView(
                    process: selectedProcess,
                    requestAction: request,
                    close: { selection = [] }
                )
                    .frame(minWidth: 300, idealWidth: 340, maxWidth: 460)
            }
        }
        .searchable(text: $searchText, prompt: "Search processes, or try cpu > 50")
        .toolbar {
            ToolbarItem {
                Picker("Show", selection: $filter) {
                    ForEach(ProcessFilter.allCases) { option in
                        Text(option.displayName).tag(option)
                    }
                }
            }
        }
        .confirmationDialogs(
            pending: $pendingAction,
            result: $actionResult,
            model: model
        )
        .onAppear { applyRequestedProcessSelection() }
        .onChange(of: model.navigation.requestedProcessIdentity) { _, _ in
            applyRequestedProcessSelection()
        }
    }

    private func applyRequestedProcessSelection() {
        guard let identity = model.navigation.requestedProcessIdentity else { return }
        if model.processes.processes.contains(where: { $0.identity == identity }) {
            selection = [identity]
        }
        // Consume the request even if the process exited between the answer and click.
        // The Processes page still opens, but Spectra never selects a reused pid.
        model.navigation.requestedProcessIdentity = nil
    }

    private var table: some View {
        VStack(spacing: 0) {
            Table(rows, selection: $selection, sortOrder: $sortOrder, columnCustomization: $columnCustomization) {
                // Grouped because the table column builder tops out at 10 direct children
                // and the full column set (section 14) is larger than that.
                Group {
                TableColumn("Process", value: \ProcessRow.name) { row in
                    HStack(spacing: 6) {
                        if model.preferences.values.processRules.isFavourite(row.snapshot) {
                            Image(systemName: "star.fill")
                                .font(.system(size: 8))
                                .foregroundStyle(Color.orange)
                        }
                        Image(systemName: row.snapshot.isApplication ? "app" : "gearshape")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                        Text(row.name)
                            .font(Theme.tableValue)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                .width(min: 150, ideal: 220)
                .customizationID("name")

                TableColumn(vocab.label(.pid), value: \ProcessRow.snapshot.pid) { row in
                    Text(String(row.snapshot.pid)).font(Theme.tableValue)
                }
                .width(min: 50, ideal: 60)
                .customizationID("pid")

                TableColumn(vocab.isPlain ? "Processor" : "% CPU", value: \ProcessRow.cpuSort) { row in
                    AvailabilityText(value: row.snapshot.cpuPercent, format: { Format.percent($0) }, compact: true)
                }
                .width(min: 60, ideal: 70)
                .customizationID("cpu")

                TableColumn(vocab.label(.footprint), value: \ProcessRow.memorySort) { row in
                    AvailabilityText(value: row.snapshot.memoryFootprint, format: { Format.bytes($0) }, compact: true)
                }
                .width(min: 70, ideal: 85)
                .customizationID("memory")

                TableColumn(vocab.label(.threads), value: \ProcessRow.threadSort) { row in
                    AvailabilityText(value: row.snapshot.threadCount, format: { String($0) }, compact: true)
                }
                .width(min: 50, ideal: 60)
                .customizationID("threads")

                TableColumn(vocab.label(.user), value: \ProcessRow.user) { row in
                    Text(row.user).font(Theme.tableValue).foregroundStyle(.secondary)
                }
                .width(min: 60, ideal: 80)
                .customizationID("user")

                TableColumn(vocab.label(.state), value: \ProcessRow.stateText) { row in
                    Text(row.stateText).font(Theme.tableValue).foregroundStyle(.secondary)
                }
                .width(min: 60, ideal: 70)
                .customizationID("state")

                TableColumn("Safety", value: \ProcessRow.safetySort) { row in
                    // Never colour alone: the level is always spelled out (section 64).
                    Text(row.assessment.level.displayName)
                        .font(Theme.caption)
                        .foregroundStyle(Theme.safetyColor(row.assessment.level))
                        .lineLimit(1)
                }
                .width(min: 90, ideal: 130)
                .customizationID("safety")
                }

                Group {
                TableColumn(vocab.label(.cpuTime), value: \ProcessRow.cpuTimeSort) { row in
                    AvailabilityText(value: row.snapshot.cpuTimeSeconds, format: { Format.cpuTime($0) }, compact: true)
                }
                .width(min: 70, ideal: 80)
                .customizationID("cputime")

                TableColumn(vocab.label(.idleWakeups), value: \ProcessRow.wakeupSort) { row in
                    AvailabilityText(
                        value: row.snapshot.idleWakeupsPerSecond,
                        format: { "\(Format.count($0))/s" },
                        compact: true
                    )
                }
                .width(min: 80, ideal: 95)
                .customizationID("wakeups")

                TableColumn(vocab.label(.diskWrite), value: \ProcessRow.diskWriteSort) { row in
                    AvailabilityText(value: row.snapshot.diskWriteRate, format: { Format.byteRate($0) }, compact: true)
                }
                .width(min: 80, ideal: 90)
                .customizationID("diskwrite")

                TableColumn(vocab.label(.parentPID), value: \ProcessRow.snapshot.parentPID) { row in
                    Text(String(row.snapshot.parentPID))
                        .font(Theme.tableValue)
                        .foregroundStyle(.secondary)
                }
                .width(min: 50, ideal: 60)
                .customizationID("ppid")

                TableColumn(vocab.isPlain ? "Graphics" : "% GPU", value: \ProcessRow.gpuSort) { row in
                    AvailabilityText(
                        value: row.snapshot.gpuPercent, format: { Format.percent($0) }, compact: true
                    )
                }
                .width(min: 60, ideal: 70)
                .customizationID("gpu")

                TableColumn(vocab.label(.energyScore), value: \ProcessRow.energySort) { row in
                    // Spectra's own score, not Apple's Energy Impact. See METRICS.md.
                    AvailabilityText(
                        value: row.snapshot.energy,
                        format: { String(format: "%.1f", $0.score) },
                        compact: true
                    )
                }
                .width(min: 55, ideal: 65)
                .customizationID("energy")

                TableColumn(vocab.isPlain ? "Down" : "Net ↓", value: \ProcessRow.networkInSort) { row in
                    AvailabilityText(
                        value: row.snapshot.networkInRate, format: { Format.byteRate($0) }, compact: true
                    )
                }
                .width(min: 70, ideal: 80)
                .customizationID("netin")

                TableColumn(vocab.isPlain ? "Up" : "Net ↑", value: \ProcessRow.networkOutSort) { row in
                    AvailabilityText(
                        value: row.snapshot.networkOutRate, format: { Format.byteRate($0) }, compact: true
                    )
                }
                .width(min: 70, ideal: 80)
                .customizationID("netout")

                TableColumn(vocab.label(.executable), value: \ProcessRow.path) { row in
                    Text(row.path)
                        .font(Theme.tableValue)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.head)
                }
                .width(min: 120, ideal: 260)
                .customizationID("path")
                }
            }
            .contextMenu(forSelectionType: ProcessIdentity.self) { identities in
                contextMenu(for: identities)
            }
            .tableStyle(.inset)

            statusBar
        }
    }

    /// Indented parent/child view (AGENTS.md section 16).
    private var tree: some View {
        let roots = ProcessTree.build(from: model.processes.processes.filter {
            let query = ProcessQuery(searchText)
            return query.isEmpty || query.matches($0)
        })
        let rows = ProcessTree.flatten(roots, expanded: expandedNodes)

        return VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button("Expand all") { expandedNodes = ProcessTree.allIdentities(roots) }
                Button("Collapse all") { expandedNodes = [] }
                Spacer()
            }
            .font(Theme.caption)
            .padding(.horizontal, 12)
            .padding(.vertical, 5)

            List(rows, selection: $selection) { node in
                HStack(spacing: 4) {
                    // Indentation encodes depth; the disclosure control only appears where
                    // there is something to disclose.
                    Spacer().frame(width: CGFloat(node.depth) * 14)
                    if node.children.isEmpty {
                        Spacer().frame(width: 14)
                    } else {
                        Button {
                            if expandedNodes.contains(node.id) {
                                expandedNodes.remove(node.id)
                            } else {
                                expandedNodes.insert(node.id)
                            }
                        } label: {
                            Image(systemName: expandedNodes.contains(node.id)
                                  ? "chevron.down" : "chevron.right")
                                .font(.system(size: 9))
                                .frame(width: 14)
                        }
                        .buttonStyle(.plain)
                    }
                    Text(node.process.name)
                        .font(Theme.tableValue)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if !node.children.isEmpty {
                        Text("(\(node.descendantCount))")
                            .font(Theme.caption)
                            .foregroundStyle(.tertiary)
                    }
                    Spacer(minLength: 8)
                    Text(String(node.process.pid))
                        .font(Theme.caption)
                        .foregroundStyle(.tertiary)
                        .frame(width: 54, alignment: .trailing)
                    AvailabilityText(
                        value: node.process.cpuPercent, format: { Format.percent($0) }, compact: true
                    )
                    .frame(width: 58, alignment: .trailing)
                    AvailabilityText(
                        value: node.process.memoryFootprint, format: { Format.bytes($0) }, compact: true
                    )
                    .frame(width: 74, alignment: .trailing)
                }
                .tag(node.id)
                .contextMenu { contextMenu(for: [node.id]) }
            }
            .listStyle(.inset)

            statusBar
        }
    }

    private var statusBar: some View {
        HStack(spacing: 12) {
            Text("\(rows.count) of \(model.processes.processes.count) processes")
                .font(Theme.caption)
                .foregroundStyle(.secondary)
            if model.processes.restrictedCount > 0 {
                HStack(spacing: 4) {
                    Text("\(model.processes.restrictedCount) restricted")
                        .font(Theme.caption)
                        .foregroundStyle(.secondary)
                    InfoTip(
                        title: "Restricted processes",
                        message: """
                            macOS does not let an unprivileged application read CPU or memory \
                            figures for processes owned by other users, which in practice means \
                            all root-owned system processes.

                            Their names, paths and relationships are still shown. The resource \
                            columns read "Restricted" rather than 0, because 0 would be a \
                            measurement Spectra never made.

                            Running Spectra with sudo lifts this, at the cost of running a \
                            monitoring app as root.
                            """
                    )
                }
            }
            if !model.preferences.values.processRules.ignored.isEmpty {
                Toggle("Show ignored", isOn: Binding(
                    get: { model.preferences.values.showIgnoredProcesses },
                    set: { model.preferences.values.showIgnoredProcesses = $0 }
                ))
                .font(Theme.caption)
                .toggleStyle(.checkbox)
            }
            Spacer()
            Text("Enumerated in \(String(format: "%.1f", model.processes.collectionDuration * 1000)) ms")
                .font(Theme.caption)
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .background(.bar)
    }

    // MARK: - Context menu (section 49)

    @ViewBuilder
    private func contextMenu(for identities: Set<ProcessIdentity>) -> some View {
        let processes = model.processes.processes.filter { identities.contains($0.identity) }
        if let process = processes.first {
            Button("Inspect") { selection = [process.identity] }
            Button("Ask Spectra") { model.askSpectraAbout(process) }
            Divider()
            Button("Copy PID") { copy(String(process.pid)) }
            Button("Copy Process Name") { copy(process.name) }
            if let path = process.executablePath {
                Button("Copy Executable Path") { copy(path) }
                Button("Reveal in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
                }
            }
            Divider()
            let rules = model.preferences.values.processRules
            Button(rules.isFavourite(process) ? "Remove from Favourites" : "Add to Favourites") {
                model.toggleFavourite(process)
            }
            Button(rules.isIgnored(process) ? "Stop Ignoring" : "Ignore Process") {
                model.toggleIgnored(process)
            }
            Divider()
            Button("Quit") { request(.init(process: process, signal: .terminate)) }
            Button("Force Quit") { request(.init(process: process, signal: .kill)) }
            if model.preferences.values.expertMode {
                Menu("Send Signal") {
                    ForEach(ProcessSignal.allCases) { signal in
                        Button(signal.name) {
                            request(.init(process: process, signal: signal))
                        }
                    }
                }
            }
        }
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private func request(_ action: PendingAction) {
        if model.preferences.values.confirmBeforeQuit || action.signal.isDangerous
            || action.assessmentLevel(model).requiresStrongConfirmation {
            pendingAction = action
        } else {
            actionResult = ActionResult(
                outcome: model.send(action.signal, to: action.process),
                process: action.process
            )
        }
    }
}

/// Table row wrapper. `Table` sorts on stored comparable values, and sorting must place
/// unmeasurable metrics last rather than treating them as zero.
struct ProcessRow: Identifiable {
    let snapshot: ProcessSnapshot
    let assessment: SafetyAssessment

    var id: ProcessIdentity { snapshot.identity }
    var name: String { snapshot.name }
    var user: String { snapshot.userName ?? String(snapshot.uid) }
    var stateText: String { snapshot.state.rawValue }
    var path: String { snapshot.executablePath ?? "—" }

    // Sentinels sort restricted rows to the bottom in descending order, which is how the
    // table is normally read.
    var cpuSort: Double { snapshot.cpuPercent.value ?? -1 }
    var memorySort: Double { snapshot.memoryFootprint.value.map { Double($0) } ?? -1 }
    var threadSort: Int { snapshot.threadCount.value ?? -1 }
    var cpuTimeSort: Double { snapshot.cpuTimeSeconds.value ?? -1 }
    var wakeupSort: Double { snapshot.idleWakeupsPerSecond.value ?? -1 }
    var diskWriteSort: Double { snapshot.diskWriteRate.value ?? -1 }
    var safetySort: Int { assessment.level.rawValue }
    var gpuSort: Double { snapshot.gpuPercent.value ?? -1 }
    var energySort: Double { snapshot.energy.value?.score ?? -1 }
    var networkInSort: Double { snapshot.networkInRate.value ?? -1 }
    var networkOutSort: Double { snapshot.networkOutRate.value ?? -1 }
}

struct PendingAction: Identifiable {
    let process: ProcessSnapshot
    let signal: ProcessSignal
    var id: String { "\(process.pid)-\(signal.rawValue)" }

    @MainActor
    func assessmentLevel(_ model: AppModel) -> SafetyLevel {
        model.assessment(for: process).level
    }
}

struct ActionResult: Identifiable {
    let outcome: TerminationOutcome
    let process: ProcessSnapshot
    var id: String { "\(process.pid)-\(String(describing: outcome))" }
}
