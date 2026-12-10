import SwiftUI

struct AssistantDataReview: View {
    let preview: AssistantRequestPreview
    let confirm: () -> Void
    let cancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Review data before sending", systemImage: "hand.raised")
                .font(.headline)
            Text(preview.settings.provider.displayName + " · " + preview.settings.model)
                .font(.callout)
            Text(preview.request.url?.absoluteString ?? "")
                .font(Theme.caption).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            if preview.isUnencryptedLocal {
                Label("Unencrypted connection to this Mac. The local server receives your key and data.",
                      systemImage: "exclamationmark.triangle")
                    .font(Theme.caption).foregroundStyle(.orange)
            }
            Text("This frozen request includes your question, system metrics, selected process names and usernames, wake reasons, alerts, and recent events. Nothing has been sent yet. The provider controls retention and processing.")
                .font(Theme.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            DisclosureGroup("Exact request body (\(preview.request.httpBody?.count ?? 0) bytes)") {
                ScrollView([.horizontal, .vertical]) {
                    Text(preview.payloadText).font(.system(size: 10, design: .monospaced))
                        .textSelection(.enabled).padding(6)
                }
                .frame(height: 220)
                .background(Color.primary.opacity(0.03))
            }
            Text("Captured \(preview.capturedAt.formatted(date: .omitted, time: .standard)). The authentication credential is sent as a header and is not displayed here. Each request requires approval; no tools or chat history are sent.")
                .font(Theme.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Cancel", action: cancel)
                Spacer()
                Button("Send reviewed data", action: confirm)
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(12)
        .background(Color.accentColor.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
        .accessibilityIdentifier("assistantDataReview")
    }
}

/// Describes enforced boundaries and actual local storage without claiming that the
/// whole app is read-only. Spectra's normal process controls remain available.
struct TrustCenterView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Privacy & Controls", systemImage: "lock.shield").font(.title2)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    section("Spectra and its assistant have different permissions",
                            "Spectra can quit, force quit, and signal processes through its normal safety and confirmation controls. The AI assistant cannot perform those actions. It can explain and offer buttons that navigate to a page or inspect a process. You decide and confirm any process action separately.")
                    section("Apple Intelligence",
                            "Uses Apple's on-device system model when available. Spectra sends no assistant request to an external provider in this mode. Monitoring and local help still work when the model is unavailable.")
                    section("External providers",
                            "Every request requires review of its exact endpoint and request body. Your question and bounded telemetry go directly to that endpoint, not a Spectra server. Process names, usernames, wake reasons, and recent events can be sensitive. The key is stored in macOS Keychain. Remote servers require HTTPS; HTTP is limited to loopback on this Mac. Redirects are refused. Response caching and cookies are disabled.")
                    section("ChatGPT subscription",
                            "Connects through OpenAI's browser sign-in and explicit ChatGPT plan permission. Spectra stores its own credentials in macOS Keychain and does not access your ChatGPT conversations. Eligible requests use your plan or credits. Sign-in and model discovery do not send telemetry. Each AI request still requires review. Manage usage and disconnect Spectra in ChatGPT usage settings.")
                    section("What stays on this Mac",
                            "Chat, timeline events, and snapshots are kept in memory for this session. Learned process baselines are saved in Application Support/Spectra/baselines.json, keyed by bundle ID or executable path; entries unseen for 30 days are pruned. Preferences and favourites are saved locally. Exported files remain where you chose to save them. Spectra has no analytics or account requirement.")
                    section("Permission requests",
                            "Spectra does not require Accessibility, Full Disk Access, or Screen Recording for its existing monitoring features. Some system-owned processes are restricted. Spectra does not ask for your password or run a privileged daemon. Spindump and System Diagnostics are commands you run yourself.")
                    section("AI development and reliability",
                            "Spectra was developed using AI coding tools. That is not a security certification. AI explanations can be wrong and do not replace measurements. The app labels estimates and unavailable values. Its developer is responsible for maintenance, support, and release decisions.")
                }
                .font(.callout)
                .textSelection(.enabled)
            }
        }
        .padding(20)
        .frame(width: 560, height: 560)
    }

    private func section(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.headline)
            Text(detail).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}
