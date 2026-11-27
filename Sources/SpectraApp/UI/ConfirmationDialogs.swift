import SwiftUI
import SpectraCore

extension View {
    func confirmationDialogs(
        pending: Binding<PendingAction?>,
        result: Binding<ActionResult?>,
        model: AppModel
    ) -> some View {
        self
            .sheet(item: pending) { action in
                TerminationConfirmationView(action: action) { confirmed in
                    pending.wrappedValue = nil
                    guard let confirmed else { return }
                    result.wrappedValue = ActionResult(
                        outcome: model.send(confirmed.signal, to: confirmed.process),
                        process: confirmed.process
                    )
                }
                .environment(model)
            }
            .sheet(item: result) { outcome in
                TerminationResultView(result: outcome) { result.wrappedValue = nil }
            }
    }
}

/// Destructive-action confirmation (AGENTS.md section 21).
///
/// Shows live figures for what is about to be terminated, states plainly what may happen,
/// and escalates its wording for system and unknown processes. Nothing here is one click.
struct TerminationConfirmationView: View {
    let action: PendingAction
    let completion: (PendingAction?) -> Void

    @Environment(AppModel.self) private var model
    @State private var staleWarning: String?

    private var process: ProcessSnapshot { action.process }
    private var assessment: SafetyAssessment { model.assessment(for: process) }
    private var isForceQuit: Bool { action.signal == .kill }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: isForceQuit ? "exclamationmark.octagon.fill" : "power")
                    .font(.system(size: 24))
                    .foregroundStyle(isForceQuit ? .red : .orange)
                Text(title)
                    .font(.title3.weight(.medium))
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let staleWarning {
                Label(staleWarning, systemImage: "exclamationmark.triangle.fill")
                    .font(Theme.caption)
                    .foregroundStyle(.orange)
            }

            // Fresh figures, so the decision is made against current data (section 68).
            VStack(alignment: .leading, spacing: 3) {
                row("Process", process.name)
                row("PID", String(process.pid))
                row("CPU", process.cpuPercent.value.map { Format.percent($0) }
                    ?? process.cpuPercent.reason?.shortText ?? "—")
                row("Memory", process.memoryFootprint.value.map { Format.bytes($0) }
                    ?? process.memoryFootprint.reason?.shortText ?? "—")
                row("Signal", "\(action.signal.name) (\(action.signal.rawValue))")
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 7))

            VStack(alignment: .leading, spacing: 5) {
                Text("What may happen")
                    .font(Theme.label)
                    .foregroundStyle(.secondary)
                Text(consequenceText)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if assessment.level.requiresStrongConfirmation {
                escalation
            }

            if process.isRoot {
                Label(
                    "This process runs as root. macOS may refuse the request unless Spectra is itself running with elevated privileges.",
                    systemImage: "lock.fill"
                )
                .font(Theme.caption)
                .foregroundStyle(.secondary)
            }

            HStack {
                Spacer()
                Button("Cancel") { completion(nil) }
                    .keyboardShortcut(.cancelAction)
                Button(confirmLabel) { completion(action) }
                    .keyboardShortcut(.defaultAction)
                    .tint(isForceQuit ? .red : .accentColor)
            }
        }
        .padding(20)
        .frame(width: 440)
        .onAppear(perform: checkFreshness)
    }

    /// If the row went stale between rendering and opening this sheet, say so before the
    /// user commits rather than after.
    private func checkFreshness() {
        switch model.revalidate(process) {
        case .unchanged:
            staleWarning = nil
        case .gone:
            staleWarning = "This process has already exited. No action will be taken."
        case .identityChanged(let newName):
            staleWarning = "PID \(process.pid) now belongs to a different process (\(newName)). No action will be taken."
        }
    }

    private var title: String {
        switch action.signal {
        case .kill: "Force quit \"\(process.name)\"?"
        case .terminate: "Quit \"\(process.name)\"?"
        default: "Send \(action.signal.name) to \"\(process.name)\"?"
        }
    }

    private var confirmLabel: String {
        switch action.signal {
        case .kill: "Force Quit"
        case .terminate: "Quit"
        default: "Send \(action.signal.name)"
        }
    }

    private var consequenceText: String {
        if isForceQuit {
            return """
                Force quitting terminates the process immediately. It cannot save or clean up \
                first, so unsaved work may be lost and other applications that depend on it \
                may be affected.
                """
        }
        return assessment.consequence
    }

    @ViewBuilder
    private var escalation: some View {
        let text: String = switch assessment.level {
        case .criticalSystemProcess:
            "This is a critical system process. Terminating it may destabilise macOS, force services to restart, or require you to log out or restart."
        case .systemProcess:
            "This is a system process. Terminating it may cause macOS services to restart or temporarily stop working."
        case .unknown:
            "Spectra could not determine what this process is, so it cannot predict the consequences of quitting it."
        default:
            ""
        }
        if !text.isEmpty {
            Label(text, systemImage: "exclamationmark.triangle.fill")
                .font(Theme.caption)
                .foregroundStyle(.red)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label)
                .font(Theme.caption)
                .foregroundStyle(.secondary)
                .frame(width: 70, alignment: .leading)
            Text(value).font(Theme.tableValue)
            Spacer()
        }
    }
}

/// Reports what actually happened, including the refusals (AGENTS.md section 67).
struct TerminationResultView: View {
    let result: ActionResult
    let dismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: symbol)
                    .font(.system(size: 22))
                    .foregroundStyle(color)
                Text(title).font(.headline)
            }
            Text(detail)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("OK") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 400)
    }

    private var title: String {
        switch result.outcome {
        case .succeeded: "Signal sent"
        case .refusedSelf: "No action taken"
        case .refusedIdentityChanged: "No action taken"
        case .refusedProcessGone: "No action taken"
        case .permissionDenied: "Unable to terminate process"
        case .failed: "Unable to terminate process"
        }
    }

    private var detail: String {
        switch result.outcome {
        case .succeeded:
            "The signal was delivered to \(result.process.name) (PID \(result.process.pid)). A process can choose to ignore a quit request, so it may take a moment to exit."
        case .refusedSelf:
            "Spectra will not signal its own process. The monitoring app remains running."
        case .refusedIdentityChanged(let newName):
            "The selected process changed before the action completed. PID \(result.process.pid) now belongs to \(newName), so Spectra did not signal it."
        case .refusedProcessGone:
            "This process exited before the action completed."
        case .permissionDenied:
            "Permission denied. macOS does not allow your user account to signal this process. It is most likely owned by root or another user."
        case .failed(let reason):
            "Reason: \(reason)"
        }
    }

    private var symbol: String {
        switch result.outcome {
        case .succeeded: "checkmark.circle.fill"
        case .refusedSelf, .refusedIdentityChanged, .refusedProcessGone: "info.circle.fill"
        case .permissionDenied, .failed: "xmark.octagon.fill"
        }
    }

    private var color: Color {
        switch result.outcome {
        case .succeeded: .green
        case .refusedSelf, .refusedIdentityChanged, .refusedProcessGone: .secondary
        case .permissionDenied, .failed: .red
        }
    }
}
