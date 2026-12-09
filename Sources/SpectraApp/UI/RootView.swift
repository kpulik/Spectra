import SwiftUI
import SpectraCore

enum SidebarItem: String, CaseIterable, Identifiable, Hashable {
    case overview, processes, cpu, memory, gpu, energy, disk, network, sensors, cache
    case snapshots, timeline, diagnostics

    var id: String { rawValue }

    var title: String {
        switch self {
        case .overview: "Overview"
        case .processes: "Processes"
        case .cpu: "CPU"
        case .memory: "Memory"
        case .gpu: "GPU"
        case .energy: "Energy"
        case .disk: "Disk"
        case .network: "Network"
        case .sensors: "Sensors"
        case .cache: "Cache"
        case .snapshots: "Snapshots"
        case .timeline: "Timeline"
        case .diagnostics: "Diagnostics"
        }
    }

    var symbol: String {
        switch self {
        case .overview: "square.grid.2x2"
        case .processes: "list.bullet.rectangle"
        case .cpu: "cpu"
        case .memory: "memorychip"
        case .gpu: "display"
        case .energy: "bolt"
        case .disk: "internaldrive"
        case .network: "network"
        case .sensors: "thermometer.medium"
        case .cache: "externaldrive.badge.icloud"
        case .snapshots: "camera.viewfinder"
        case .timeline: "list.bullet.indent"
        case .diagnostics: "stethoscope"
        }
    }
}

/// The detail pane's content, extracted so it can be measured on its own. Inside a
/// NavigationSplitView the hosted view always reports the container's size, so a
/// measurement taken through RootView cannot tell a real page from an empty one.
struct DetailContentView: View {
    let destination: SidebarItem

    var body: some View {
        switch destination {
        case .overview: OverviewView()
        case .processes: ProcessListView()
        case .cpu: CPUView()
        case .memory: MemoryView()
        case .gpu: GPUView()
        case .energy: EnergyView()
        case .disk: DiskView()
        case .network: NetworkView()
        case .sensors: SensorsView()
        case .cache: CacheView()
        case .snapshots: SnapshotsView()
        case .timeline: TimelineView()
        case .diagnostics: DiagnosticsView()
        }
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        @Bindable var navigation = model.navigation

        NavigationSplitView {
            List(selection: $navigation.sidebarSelection) {
                Section {
                    row(.overview)
                    row(.processes)
                }
                Section("Resources") {
                    row(.cpu)
                    row(.memory)
                    row(.gpu)
                    row(.energy)
                    row(.disk)
                    row(.network)
                    row(.sensors)
                    row(.cache)
                }
                Section("Analysis") {
                    row(.snapshots)
                    row(.timeline)
                    row(.diagnostics)
                }
            }
            .navigationSplitViewColumnWidth(min: 170, ideal: 190, max: 240)
        } detail: {
            DetailContentView(destination: navigation.sidebarSelection)
                .frame(minWidth: 640, minHeight: 420)
                .toolbar { toolbarContent }
        }
        .navigationTitle(navigation.sidebarSelection.title)
        .inspector(isPresented: $model.isAssistantPresented) {
            AssistantSidebarView(isPresented: $model.isAssistantPresented)
                .environment(model)
                .inspectorColumnWidth(min: 320, ideal: 380, max: 500)
        }
    }

    private func row(_ item: SidebarItem) -> some View {
        Label {
            Text(item.title)
        } icon: {
            Image(systemName: item.symbol)
                .symbolRenderingMode(.monochrome)
                .foregroundStyle(Color.primary)
        }
        .tag(item)
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .status) {
            if model.isPaused, let last = model.lastSampleTime {
                // Never let a frozen view masquerade as live data (section 79).
                HStack(spacing: 5) {
                    Image(systemName: "pause.circle.fill")
                    Text("PAUSED")
                        .font(Theme.label)
                    Text("Last sample \(last.formatted(date: .omitted, time: .standard))")
                        .font(Theme.caption)
                        .foregroundStyle(.secondary)
                }
                .foregroundStyle(.orange)
            }
        }
        ToolbarItem {
            Picker("Language", selection: languageBinding) {
                ForEach(LanguageMode.allCases) { mode in
                    Text(mode.displayName).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .help("Switch between technical terminology and plain English")
        }
        ToolbarItem {
            Button {
                model.captureSnapshot()
            } label: {
                Label("Capture Snapshot", systemImage: "camera.viewfinder")
            }
            .help("Capture the current state for later comparison")
        }
        ToolbarItem {
            Button {
                model.isPaused.toggle()
            } label: {
                Label(
                    model.isPaused ? "Resume" : "Pause",
                    systemImage: model.isPaused ? "play.fill" : "pause.fill"
                )
            }
            .help(model.isPaused ? "Resume live sampling" : "Freeze the current values")
        }
        ToolbarItem {
            Button {
                model.isAssistantPresented.toggle()
            } label: {
                Label("Spectra Assistant", systemImage: "sparkles")
            }
            .help("Ask the on-device assistant about this Mac")
        }
        ToolbarItem {
            SettingsLink {
                Label("Settings", systemImage: "gearshape")
            }
        }
    }

    private var languageBinding: Binding<LanguageMode> {
        Binding(
            get: { model.preferences.values.languageMode },
            set: { model.preferences.values.languageMode = $0 }
        )
    }
}

/// Section heading used across the resource views.
struct SectionHeader: View {
    let title: String
    var help: String?

    var body: some View {
        HStack(spacing: 4) {
            Text(title)
                .font(Theme.label)
                .foregroundStyle(.secondary)
                .textCase(.uppercase)
            if let help {
                InfoTip(title: title, message: help)
            }
            Spacer()
        }
    }
}

/// Compact metric card used on the Overview and resource pages.
struct MetricCard: View {
    let title: String
    let value: String
    var caption: String?
    var captionColor: Color = .secondary
    var help: String?
    var sparkline: [TimeSeriesPoint]?
    var sparkMaximum: Double?
    var valueColor: Color = .primary

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Text(title)
                    .font(Theme.label)
                    .foregroundStyle(.secondary)
                if let help { InfoTip(title: title, message: help) }
            }
            Text(value)
                .font(Theme.cardValue)
                .foregroundStyle(valueColor)
            if let caption {
                Text(caption)
                    .font(Theme.caption)
                    .foregroundStyle(captionColor)
            }
            if let sparkline, sparkline.count > 1 {
                Sparkline(
                    points: sparkline,
                    fixedMaximum: sparkMaximum,
                    accessibilityLabel: "\(title) trend. Current value: \(value)."
                )
                    .frame(height: 22)
                    .padding(.top, 2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title): \(value)\(caption.map { ", \($0)" } ?? "")\(sparkline?.count ?? 0 > 1 ? ". Recent trend shown." : "")")
    }
}

/// Shown when a whole subsystem has no data, instead of a page of zeroes.
struct UnavailableCard: View {
    let title: String
    let reason: String
    var symbol = "questionmark.circle"

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 26))
                .foregroundStyle(.tertiary)
            Text(title).font(.headline)
            Text(reason)
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: 420)
        .padding(24)
        .frame(maxWidth: .infinity)
    }
}
