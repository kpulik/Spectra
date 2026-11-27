import SwiftUI
import SpectraCore

/// Editor for a list of configured metrics.
///
/// The menu bar and the overlay are configured identically - pick metrics, pick how each is
/// drawn, order them - so they share one editor rather than drifting apart.
struct MetricItemEditor: View {
    @Binding var items: [MetricItem]
    /// Graphs are offered only where the surface can draw them.
    var allowsGraphs = true
    var footer: String?

    @State private var metricToAdd: MetricKind = .cpu

    var body: some View {
        Section {
            if items.isEmpty {
                Text("Nothing selected. Add a metric below.")
                    .font(Theme.caption)
                    .foregroundStyle(.tertiary)
            }
            ForEach($items) { $item in
                row(for: $item)
            }
            .onMove { source, destination in
                items.move(fromOffsets: source, toOffset: destination)
            }

            HStack {
                Picker("Add", selection: $metricToAdd) {
                    ForEach(MetricKind.allCases) { Text($0.displayName).tag($0) }
                }
                Button("Add") {
                    items.append(
                        MetricItem(
                            metric: metricToAdd,
                            style: allowsGraphs ? .valueAndGraph : .value
                        )
                    )
                }
            }
        } header: {
            Text("Metrics")
        } footer: {
            if let footer {
                Text(footer).font(Theme.caption).foregroundStyle(.tertiary)
            }
        }
    }

    private func row(for item: Binding<MetricItem>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Picker("", selection: item.metric) {
                    ForEach(MetricKind.allCases) { Text($0.displayName).tag($0) }
                }
                .labelsHidden()

                Spacer()

                Button(role: .destructive) {
                    items.removeAll { $0.id == item.wrappedValue.id }
                } label: {
                    Image(systemName: "trash").font(.system(size: 10))
                }
                .buttonStyle(.borderless)
            }
            HStack(spacing: 10) {
                if allowsGraphs {
                    Picker("", selection: item.style) {
                        ForEach(MetricDisplayStyle.allCases) { Text($0.displayName).tag($0) }
                    }
                    .labelsHidden()
                    .frame(width: 150)
                }
                Toggle("Show label", isOn: item.showLabel)
                    .font(Theme.caption)
                if allowsGraphs, item.wrappedValue.style.showsGraph {
                    Picker("Graph width", selection: item.graphWidth) {
                        ForEach(GraphWidth.allCases) { Text($0.displayName).tag($0) }
                    }
                    .labelsHidden()
                    .frame(width: 100)
                }
                Spacer()
                // Ordering is only meaningful when several are configured.
                if items.count > 1 {
                    Button {
                        move(item.wrappedValue, by: -1)
                    } label: { Image(systemName: "arrow.up").font(.system(size: 9)) }
                        .buttonStyle(.borderless)
                    Button {
                        move(item.wrappedValue, by: 1)
                    } label: { Image(systemName: "arrow.down").font(.system(size: 9)) }
                        .buttonStyle(.borderless)
                }
            }
        }
        .padding(.vertical, 3)
    }

    private func move(_ item: MetricItem, by offset: Int) {
        guard let index = items.firstIndex(where: { $0.id == item.id }) else { return }
        let target = index + offset
        guard target >= 0, target < items.count else { return }
        items.swapAt(index, target)
    }
}
