import SwiftUI
import SpectraCore

struct AssistantSidebarView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openSettings) private var openSettings
    @Binding var isPresented: Bool
    @State private var question = ""
    @State private var showPrivacy = false

    private var assistant: SpectraAssistant { model.assistant }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()

            conversation
            Divider()
            composer
        }
        .frame(minWidth: 320)
        .sheet(isPresented: $showPrivacy) { TrustCenterView() }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Spectra Assistant", systemImage: "sparkles")
                    .font(.headline)
                Spacer()
                Button { showPrivacy = true } label: {
                    Image(systemName: "lock.shield")
                }
                .buttonStyle(.borderless).help("Privacy and controls")
                if !assistant.messages.isEmpty {
                    Button("Clear") { assistant.clear() }
                        .font(Theme.caption)
                        .buttonStyle(.borderless)
                }
                Button {
                    isPresented = false
                } label: {
                    Image(systemName: "xmark")
                }
                .buttonStyle(.borderless)
                .help("Close assistant")
            }

            Label(assistant.providerTitle, systemImage: "lock.shield")
                .font(Theme.caption)
                .foregroundStyle(.secondary)
            if model.assistantSettings.values.provider == .chatGPTSubscription {
                HStack {
                    Text(model.chatGPTSubscription.canUsePlan ? "Using ChatGPT plan" : "ChatGPT plan not connected")
                    Link("Manage usage", destination: ChatGPTSubscription.usageURL)
                }
                .font(Theme.caption)
            }
            Text("The assistant only explains. Spectra's Quit, Force Quit, and signal controls remain available separately, with your confirmation.")
                .font(Theme.caption)
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
    }

    private var conversation: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if assistant.availability != .available {
                        Text(assistant.providerExplanation)
                            .font(Theme.caption).foregroundStyle(.secondary)
                        Text("Local help about Spectra settings still works.")
                            .font(Theme.caption)
                    }
                    if assistant.messages.isEmpty {
                        welcome
                    }
                    ForEach(assistant.messages) { message in
                        messageView(message)
                            .id(message.id)
                    }
                    if assistant.isResponding {
                        HStack(spacing: 7) {
                            ProgressView().controlSize(.small)
                            Text("Reading live telemetry…")
                                .font(Theme.caption)
                                .foregroundStyle(.secondary)
                            Button("Stop") { assistant.cancelResponse() }
                        }
                        .id("responding")
                    }
                    if let preview = assistant.pendingRequest {
                        AssistantDataReview(preview: preview) {
                            Task { await assistant.confirmPendingRequest() }
                        } cancel: {
                            question = preview.question
                            assistant.cancelPendingRequest()
                        }
                        .id("review")
                    }
                    if let error = assistant.errorMessage {
                        Label(error, systemImage: "exclamationmark.triangle")
                            .font(Theme.caption)
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(12)
            }
            .onChange(of: assistant.messages.count) { _, _ in
                if let id = assistant.messages.last?.id {
                    withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(id, anchor: .bottom) }
                }
            }
            .onChange(of: assistant.isResponding) { _, responding in
                if responding {
                    withAnimation(.easeOut(duration: 0.2)) {
                        proxy.scrollTo("responding", anchor: .bottom)
                    }
                }
            }
            .onChange(of: assistant.pendingRequest?.id) { _, id in
                if id != nil { proxy.scrollTo("review", anchor: .bottom) }
            }
        }
    }

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Ask what is using resources, why the Mac feels slow, what a process does, or where a Spectra setting lives.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            suggestion("Why does my Mac feel slow?")
            suggestion("What is keeping this Mac awake?")
            suggestion("Which processes are unusual right now?")
            suggestion("Where can I customize the menu bar?")
        }
        .padding(12)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
    }

    private func suggestion(_ text: String) -> some View {
        Button(text) {
            question = text
            submit()
        }
        .buttonStyle(.link)
        .font(Theme.caption)
    }

    private func messageView(_ message: AssistantMessage) -> some View {
        VStack(alignment: message.role == .user ? .trailing : .leading, spacing: 7) {
            Text(message.text)
                .font(.callout)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .padding(9)
                .background(
                    message.role == .user
                        ? Color.accentColor.opacity(0.14)
                        : Color.primary.opacity(0.05),
                    in: RoundedRectangle(cornerRadius: 8)
                )

            if message.role == .assistant {
                if let destination = message.destination {
                    Button(destination.title) { navigate(to: destination) }
                        .font(Theme.caption)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
                ForEach(message.relatedProcesses) { process in
                    Button {
                        model.navigation.inspect(process.identity)
                    } label: {
                        Label("Inspect \(process.name) (PID \(process.pid))", systemImage: "info.circle")
                    }
                    .font(Theme.caption)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
        }
        .frame(maxWidth: .infinity,
               alignment: message.role == .user ? .trailing : .leading)
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 7) {
            TextField("Ask about this Mac", text: $question, axis: .vertical)
                .lineLimit(1...5)
                .textFieldStyle(.roundedBorder)
                .onSubmit { submit() }

            HStack {
                Text(model.isPaused ? "Using paused telemetry" : "Using live telemetry")
                    .font(Theme.caption)
                    .foregroundStyle(
                        model.isPaused ? Color.orange : Color.secondary.opacity(0.65)
                    )
                Spacer()
                Button(model.assistantSettings.values.provider == .appleIntelligence ? "Send" : "Review & Send") { submit() }
                    .keyboardShortcut(.return, modifiers: [.command])
                    .disabled(question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                              || assistant.isResponding || assistant.pendingRequest != nil)
            }
        }
        .padding(12)
    }

    private func submit() {
        guard !assistant.isResponding, assistant.pendingRequest == nil else { return }
        let prompt = question
        question = ""
        Task { await assistant.send(prompt, model: model) }
    }

    private func navigate(to destination: AssistantDestination) {
        model.navigation.open(destination)
        if destination.settingsTab != nil { openSettings() }
    }
}
