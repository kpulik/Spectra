import SwiftUI

struct ChatGPTSubscriptionSettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var selectionError: String?

    var body: some View {
        @Bindable var subscription = model.chatGPTSubscription
        Section {
            Text("Use your ChatGPT plan for eligible AI requests. Availability depends on your account, workspace, and OpenAI's plan usage preview.")
                .font(.caption).foregroundStyle(.secondary)
            if !subscription.connections.isEmpty {
                Picker("Connection", selection: Binding(
                    get: { subscription.selectedID },
                    set: { id in
                        guard let id else { return }
                        do {
                            model.assistant.clear()
                            try subscription.select(id)
                            syncModel()
                            Task { await subscription.loadModels(); syncModel() }
                        } catch { selectionError = error.localizedDescription }
                    }
                )) {
                    Text("Choose a connection").tag(Optional<UUID>.none)
                    ForEach(subscription.connections) { connection in
                        Text(connection.label).tag(Optional(connection.id))
                    }
                }
                .disabled(subscription.isWorking)
            }
            HStack {
                Button("Continue with ChatGPT") {
                    model.assistant.clear()
                    Task { await subscription.signIn(); syncModel() }
                }
                .disabled(subscription.isWorking)
                if subscription.isWorking {
                    ProgressView().controlSize(.small)
                    if subscription.isSigningIn {
                        Button("Cancel sign-in") { subscription.cancelSignIn() }
                    }
                } else if !subscription.connections.isEmpty {
                    Button("Add account") {
                        model.assistant.clear()
                        Task { await subscription.signIn(newAccount: true); syncModel() }
                    }
                    if subscription.selected?.accessToken != nil {
                        Button("Sign out") {
                            model.assistant.clear()
                            Task { await subscription.signOut(); syncModel() }
                        }
                    }
                }
            }
            if subscription.canUsePlan {
                Label("Using ChatGPT plan", systemImage: "checkmark.circle")
                    .font(.caption)
                if !subscription.models.isEmpty {
                    Picker("Model", selection: Binding(
                        get: { subscription.selected?.model ?? "" },
                        set: { slug in
                            do { try subscription.chooseModel(slug); syncModel() }
                            catch { selectionError = error.localizedDescription }
                        }
                    )) {
                        ForEach(subscription.models) { item in Text(item.display_name).tag(item.slug) }
                    }
                }
                Button("Refresh models") { Task { await subscription.loadModels(); syncModel() } }
                    .disabled(subscription.isWorking)
            }
            Link("Manage usage", destination: ChatGPTSubscription.usageURL)
            if let error = selectionError ?? subscription.errorMessage {
                Text(error).font(.caption).foregroundStyle(.orange).textSelection(.enabled)
            }
        } header: {
            Text("ChatGPT subscription")
        } footer: {
            Text("Sign in in your browser. Spectra stores its own connection in macOS Keychain. Requests use your ChatGPT plan or credits and still require review before telemetry is sent.")
        }
        .task {
            if subscription.canUsePlan { await subscription.loadModels() }
            syncModel()
        }
        .onChange(of: subscription.revision) { _, _ in model.refreshAssistant() }
        .alert("You're using your ChatGPT plan", isPresented: $subscription.showWelcome) {
            Button("Got it") { subscription.dismissWelcome() }
        } message: {
            Text("Eligible AI requests in Spectra use your ChatGPT plan or credits. You can manage usage and app access in ChatGPT settings.")
        }
    }

    private func syncModel() {
        guard model.assistantSettings.values.provider == .chatGPTSubscription else { return }
        model.assistantSettings.values.model = model.chatGPTSubscription.selected?.model ?? ""
        model.refreshAssistant()
    }
}
