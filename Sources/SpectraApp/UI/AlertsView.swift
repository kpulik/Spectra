import SwiftUI
import SpectraCore

/// Alert rule editor (AGENTS.md sections 50 and 51).
struct AlertSettings: View {
    @Environment(AppModel.self) private var model
    @State private var newMetric: AlertMetric = .cpuTotal

    private var rules: [AlertRule] { model.preferences.values.alertRules }

    var body: some View {
        Form {
            Section {
                Toggle(
                    "Show macOS notifications",
                    isOn: Binding(
                        get: { model.preferences.values.alertNotificationsEnabled },
                        set: { model.preferences.values.alertNotificationsEnabled = $0 }
                    )
                )
                Text("""
                    Alerts always appear inside Spectra. This also sends them to \
                    Notification Centre. Permission is requested the first time an alert \
                    actually fires, not now.
                    """)
                    .font(Theme.caption)
                    .foregroundStyle(.tertiary)
            } header: {
                Text("Notifications")
            }

            Section {
                if rules.isEmpty {
                    Text("No alerts yet. Add one below.")
                        .font(Theme.caption)
                        .foregroundStyle(.tertiary)
                }
                ForEach(rules) { rule in
                    AlertRuleRow(rule: rule)
                }
            } header: {
                Text("Rules")
            } footer: {
                Text("""
                    An alert only fires if the condition holds for the whole duration, so a \
                    brief spike stays quiet. Once fired it will not fire again until the \
                    value recovers past a margin beyond the threshold, and repeats are \
                    limited by the cooldown.
                    """)
                    .font(Theme.caption)
                    .foregroundStyle(.tertiary)
            }

            Section {
                HStack {
                    Picker("Watch", selection: $newMetric) {
                        ForEach(AlertMetric.allCases) { Text($0.displayName).tag($0) }
                    }
                    Button("Add rule") { add() }
                }
            }
        }
        .formStyle(.grouped)
    }

    private func add() {
        var rules = model.preferences.values.alertRules
        rules.append(AlertRule(metric: newMetric, threshold: newMetric.suggestedThreshold))
        model.preferences.values.alertRules = rules
    }
}

private struct AlertRuleRow: View {
    let rule: AlertRule
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Toggle("", isOn: binding(\.isEnabled)).labelsHidden()
                Text(rule.metric.displayName).font(Theme.tableValue)
                Spacer()
                Button(role: .destructive) { remove() } label: {
                    Image(systemName: "trash").font(.system(size: 10))
                }
                .buttonStyle(.borderless)
            }

            HStack(spacing: 6) {
                Picker("", selection: binding(\.comparison)) {
                    ForEach(AlertComparison.allCases) { Text($0.displayName).tag($0) }
                }
                .labelsHidden()
                .frame(width: 120)

                TextField(
                    "Threshold",
                    value: binding(\.threshold),
                    format: .number.precision(.fractionLength(0...2))
                )
                .frame(width: 90)
                Text(rule.metric.unit).font(Theme.caption).foregroundStyle(.secondary)

                Spacer()
                Text("for").font(Theme.caption).foregroundStyle(.secondary)
                TextField("Seconds", value: binding(\.duration), format: .number)
                    .frame(width: 50)
                Text("s").font(Theme.caption).foregroundStyle(.secondary)
            }

            HStack(spacing: 6) {
                Text("Repeat at most every").font(Theme.caption).foregroundStyle(.secondary)
                TextField("Cooldown", value: binding(\.cooldown), format: .number)
                    .frame(width: 60)
                Text("s").font(Theme.caption).foregroundStyle(.secondary)
                Spacer()
                // Showing the computed recovery point makes the hysteresis visible rather
                // than a hidden surprise.
                Text("clears below \(AlertEngine.format(rule.clearThreshold, for: rule.metric))")
                    .font(Theme.caption)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.vertical, 4)
        .opacity(rule.isEnabled ? 1 : 0.5)
    }

    private func binding<T>(_ keyPath: WritableKeyPath<AlertRule, T>) -> Binding<T> {
        Binding(
            get: { rule[keyPath: keyPath] },
            set: { newValue in
                var rules = model.preferences.values.alertRules
                guard let index = rules.firstIndex(where: { $0.id == rule.id }) else { return }
                rules[index][keyPath: keyPath] = newValue
                model.preferences.values.alertRules = rules
            }
        )
    }

    private func remove() {
        model.preferences.values.alertRules.removeAll { $0.id == rule.id }
    }
}

/// Banner shown on the Overview while any alert is firing.
struct ActiveAlertsBanner: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if !model.activeAlerts.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(model.activeAlerts) { alert in
                    HStack(spacing: 8) {
                        Image(systemName: "bell.badge.fill").foregroundStyle(.orange)
                        Text(alert.message)
                            .font(Theme.caption)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Text(alert.date.formatted(date: .omitted, time: .shortened))
                            .font(Theme.caption)
                            .foregroundStyle(.tertiary)
                    }
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
        }
    }
}

/// Alert history, shown in Diagnostics.
struct AlertHistoryList: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: "Alert history")
            if model.alertHistory.isEmpty {
                Text("Nothing has triggered this session.")
                    .font(Theme.caption)
                    .foregroundStyle(.tertiary)
            }
            ForEach(model.alertHistory.prefix(25)) { event in
                HStack(spacing: 8) {
                    Image(systemName: event.kind == .triggered
                          ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(event.kind == .triggered ? .orange : .green)
                    Text(event.message)
                        .font(Theme.caption)
                        .lineLimit(2)
                    Spacer()
                    Text(event.date.formatted(date: .omitted, time: .standard))
                        .font(Theme.caption)
                        .foregroundStyle(.tertiary)
                }
            }
        }
    }
}
