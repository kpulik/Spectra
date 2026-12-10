import AppKit
import Foundation
import Observation

struct ChatGPTConnection: Codable, Identifiable, Equatable {
    let id: UUID
    var clientID: String
    var subject: String?
    var email: String?
    var accessToken: String?
    var refreshToken: String?
    var idToken: String?
    var expiresAt: Date?
    var scopes: [String] = []
    var model: String = ""

    var canUsePlan: Bool { subject != nil && accessToken != nil && scopes.contains("chatgpt.tokens.use.direct") }
    var label: String { (email ?? "ChatGPT connection") + " · " + String(id.uuidString.prefix(6)) }
}

struct ChatGPTModel: Decodable, Identifiable, Equatable {
    let slug: String
    let display_name: String
    let visibility: String
    var id: String { slug }
}

private struct ChatGPTVault: Codable {
    var connections: [ChatGPTConnection] = []
    var selectedID: UUID?
}

private struct ChatGPTTokenResponse: Decodable {
    let access_token: String?
    let refresh_token: String?
    let id_token: String?
    let token_type: String?
    let expires_in: Double?
    let scope: String?
}

@MainActor
@Observable
final class ChatGPTSubscription {
    static let usageURL = URL(string: "https://chatgpt.com/settings/usage")!
    private(set) var connections: [ChatGPTConnection] = []
    private(set) var selectedID: UUID?
    private(set) var models: [ChatGPTModel] = []
    private(set) var isWorking = false
    private var isSigningOut = false
    private(set) var errorMessage: String?
    var showWelcome = false
    private var listener: ChatGPTLoopback?
    private var refreshTask: Task<ChatGPTConnection, Error>?
    private var refreshID: UUID?
    private var generation = UUID()
    private let hostID: String
    private let requestData: (URLRequest) async throws -> Data
    private let save: (String) throws -> Void
    private let defaults: UserDefaults

    var selected: ChatGPTConnection? { connections.first { $0.id == selectedID } }
    var canUsePlan: Bool { !isSigningOut && selected?.canUsePlan == true }
    var isSigningIn: Bool { listener != nil }
    var revision: UUID { generation }

    init(defaults: UserDefaults = .standard,
         load: () -> String? = { AssistantKeychain.apiKey(for: .chatGPTSubscription) },
         save: @escaping (String) throws -> Void = { try AssistantKeychain.save($0, for: .chatGPTSubscription) },
         requestData: @escaping (URLRequest) async throws -> Data = ChatGPTHTTP.data) {
        self.defaults = defaults
        self.save = save
        self.requestData = requestData
        let key = "com.spectra.chatgpt.host-id"
        if let saved = defaults.string(forKey: key), saved.hasPrefix("urn:uuid:") {
            hostID = saved
        } else {
            let created = "urn:uuid:" + UUID().uuidString.lowercased()
            defaults.set(created, forKey: key)
            hostID = created
        }
        if let text = load() {
            do {
                let vault = try JSONDecoder().decode(ChatGPTVault.self, from: Data(text.utf8))
                connections = vault.connections
                selectedID = vault.selectedID
            } catch { errorMessage = "The saved ChatGPT connection could not be loaded. Connect again in Settings." }
        }
    }

    func select(_ id: UUID) throws {
        guard !isWorking, connections.contains(where: { $0.id == id }) else { return }
        generation = UUID()
        refreshTask?.cancel()
        refreshTask = nil
        refreshID = nil
        try persist(connections, selectedID: id)
        models = []
        errorMessage = nil
    }

    func chooseModel(_ slug: String) throws {
        guard let connection = selected, models.contains(where: { $0.slug == slug }) else { return }
        var updated = connection
        updated.model = slug
        try replace(updated)
    }

    func signIn(newAccount: Bool = false, openBrowser: (URL) -> Bool = { NSWorkspace.shared.open($0) }) async {
        guard !isWorking else { return }
        isWorking = true
        errorMessage = nil
        generation = UUID()
        let epoch = generation
        let existing = newAccount ? nil : selected
        let loopback = ChatGPTLoopback()
        listener = loopback
        defer { loopback.cancel(); listener = nil; isWorking = false }
        do {
            let redirect = try await loopback.start()
            let attempt = try ChatGPTAuthorizationAttempt(clientID: existing?.clientID, redirectURI: redirect)
            loopback.prepare(attempt)
            guard openBrowser(attempt.authorizationURL(hostID: hostID, idTokenHint: existing?.idToken)) else {
                throw ChatGPTAuthError.browserUnavailable
            }
            let callbackURL = try await loopback.wait()
            guard epoch == generation else { throw CancellationError() }
            let callback = try attempt.callback(callbackURL)
            var connection = existing ?? ChatGPTConnection(id: UUID(), clientID: callback.clientID)
            // Retain an issued registration even if exchange expires. It is not usable
            // until its identity and granted scopes have been validated.
            if existing == nil {
                try persist(connections + [connection], selectedID: selectedID)
            }
            let tokenData = try await requestData(ChatGPTHTTP.formRequest(url: Self.tokenURL, values: [
                "grant_type": "authorization_code", "client_id": callback.clientID,
                "code": callback.code, "code_verifier": attempt.verifier,
                "redirect_uri": redirect.absoluteString, "resource": "https://api.openai.com/v1",
            ]))
            let tokens = try JSONDecoder().decode(ChatGPTTokenResponse.self, from: tokenData)
            guard epoch == generation else { throw CancellationError() }
            guard let idToken = tokens.id_token else { throw ChatGPTAuthError.invalidTokens }
            let jwks = try await requestData(URLRequest(url: Self.jwksURL))
            let identity = try ChatGPTIdentityVerifier.verify(idToken, jwks: jwks, clientID: callback.clientID, nonce: attempt.nonce)
            guard existing?.subject == nil || existing?.subject == identity.subject else { throw ChatGPTAuthError.invalidIdentity }
            connection.subject = identity.subject
            connection.email = identity.email
            connection.idToken = idToken
            connection = try Self.applying(tokens, to: connection, initial: true)
            guard epoch == generation else { throw CancellationError() }
            try replace(connection, select: true)
            if connection.canUsePlan {
                if !defaults.bool(forKey: "com.spectra.chatgpt.welcomed") { showWelcome = true }
                await loadModels()
            } else { errorMessage = ChatGPTAuthError.planPermissionRequired.localizedDescription }
        } catch is CancellationError {
            errorMessage = "ChatGPT connection changed. Try again."
        } catch {
            errorMessage = Self.safeMessage(error)
        }
    }

    func cancelSignIn() { generation = UUID(); listener?.cancel() }

    func dismissWelcome() {
        defaults.set(true, forKey: "com.spectra.chatgpt.welcomed")
        showWelcome = false
    }

    func loadModels() async {
        guard let id = selectedID else { return }
        let epoch = generation
        do {
            let token = try await accessToken(for: id)
            var request = URLRequest(url: URL(string: "https://api.openai.com/v1/models")!)
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            let data = try await requestData(request)
            let catalog = try Self.decodeModels(data)
            guard selectedID == id, generation == epoch else { return }
            models = catalog
            if let connection = selected, !catalog.contains(where: { $0.slug == connection.model }), let first = catalog.first {
                try chooseModel(first.slug)
            }
            errorMessage = catalog.isEmpty ? "No models are available for this ChatGPT connection." : nil
        } catch {
            guard selectedID == id, generation == epoch else { return }
            models = []
            errorMessage = Self.safeMessage(error)
        }
    }

    static func decodeModels(_ data: Data) throws -> [ChatGPTModel] {
        struct Catalog: Decodable { let models: [ChatGPTModel] }
        let models = try JSONDecoder().decode(Catalog.self, from: data).models.filter { $0.visibility == "list" && !$0.slug.isEmpty }
        guard Set(models.map(\.slug)).count == models.count else { throw ChatGPTAuthError.invalidTokens }
        return models
    }

    func accessToken(for id: UUID) async throws -> String {
        guard !isSigningOut else { throw ChatGPTAuthError.disconnected }
        guard let connection = selected, connection.id == id else { throw ChatGPTAuthError.disconnected }
        guard connection.canUsePlan else { throw ChatGPTAuthError.planPermissionRequired }
        if let token = connection.accessToken, let expiry = connection.expiresAt, expiry.timeIntervalSinceNow > 60 { return token }
        let epoch = generation
        let task: Task<ChatGPTConnection, Error>
        let taskID: UUID
        if let pending = refreshTask, let id = refreshID { task = pending; taskID = id }
        else {
            let requestData = self.requestData
            taskID = UUID()
            task = Task {
                guard let refresh = connection.refreshToken else { throw ChatGPTAuthError.disconnected }
                let data = try await requestData(ChatGPTHTTP.formRequest(url: Self.tokenURL, values: [
                    "grant_type": "refresh_token", "client_id": connection.clientID,
                    "refresh_token": refresh, "resource": "https://api.openai.com/v1",
                ]))
                let tokens = try JSONDecoder().decode(ChatGPTTokenResponse.self, from: data)
                if let jwt = tokens.id_token {
                    let keys = try await requestData(URLRequest(url: Self.jwksURL))
                    let identity = try ChatGPTIdentityVerifier.verify(jwt, jwks: keys, clientID: connection.clientID, nonce: nil)
                    guard identity.subject == connection.subject else { throw ChatGPTAuthError.invalidIdentity }
                }
                return try Self.applying(tokens, to: connection, initial: false)
            }
            refreshTask = task
            refreshID = taskID
        }
        defer { if refreshID == taskID { refreshTask = nil; refreshID = nil } }
        let renewed = try await task.value
        guard selectedID == id, generation == epoch else { throw ChatGPTAuthError.disconnected }
        try Task.checkCancellation()
        try replace(renewed)
        guard renewed.canUsePlan, let token = renewed.accessToken else { throw ChatGPTAuthError.planPermissionRequired }
        return token
    }

    func signOut() async {
        guard !isWorking, var connection = selected else { return }
        isWorking = true
        isSigningOut = true
        generation = UUID()
        refreshTask?.cancel()
        refreshTask = nil
        refreshID = nil
        defer { isWorking = false; isSigningOut = false }
        var revoked = false
        if let token = connection.refreshToken {
            do {
                let discovery = try await requestData(URLRequest(url: URL(string: "https://auth.openai.com/.well-known/openid-configuration")!))
                guard let object = try JSONSerialization.jsonObject(with: discovery) as? [String: Any],
                      object["issuer"] as? String == "https://auth.openai.com",
                      let endpoint = object["revocation_endpoint"] as? String,
                      let url = URL(string: endpoint), url.scheme == "https", url.host == "auth.openai.com",
                      url.user == nil, url.password == nil, url.query == nil, url.fragment == nil, url.port == nil else {
                    throw ChatGPTAuthError.invalidTokens
                }
                _ = try await requestData(ChatGPTHTTP.formRequest(url: url, values: [
                    "token": token, "token_type_hint": "refresh_token", "client_id": connection.clientID,
                ]))
                revoked = true
            } catch { /* Clear locally even when the network cannot confirm revocation. */ }
        }
        connection.accessToken = nil
        connection.refreshToken = nil
        connection.idToken = nil
        connection.expiresAt = nil
        connection.scopes = []
        do {
            try replace(connection)
            models = []
            errorMessage = revoked ? nil : "Signed out locally. Remote revocation was not confirmed. Disconnect Spectra in ChatGPT usage settings."
        } catch {
            // A Keychain failure must not leave the in-memory session usable.
            connections = connections.map { $0.id == connection.id ? connection : $0 }
            models = []
            errorMessage = "Signed out for this session, but saved credentials could not be cleared. Disconnect Spectra in ChatGPT usage settings."
        }
    }

    private static let tokenURL = URL(string: "https://auth.openai.com/api/accounts/oauth/token")!
    private static let jwksURL = URL(string: "https://auth.openai.com/.well-known/jwks.json")!

    private static func applying(_ tokens: ChatGPTTokenResponse, to connection: ChatGPTConnection, initial: Bool) throws -> ChatGPTConnection {
        if initial, let scopes = tokens.scope, !scopes.split(separator: " ").contains("chatgpt.tokens.use.direct") {
            var result = connection
            result.accessToken = nil
            result.refreshToken = tokens.refresh_token
            result.expiresAt = nil
            result.scopes = scopes.split(separator: " ").map(String.init)
            return result
        }
        guard tokens.token_type?.lowercased() == "bearer",
              let access = tokens.access_token, !access.isEmpty,
              let seconds = tokens.expires_in, seconds.isFinite, seconds > 0,
              !initial || tokens.scope != nil else { throw ChatGPTAuthError.invalidTokens }
        var result = connection
        result.accessToken = access
        result.refreshToken = tokens.refresh_token ?? connection.refreshToken
        result.idToken = tokens.id_token ?? connection.idToken
        result.expiresAt = Date().addingTimeInterval(seconds)
        if let scope = tokens.scope { result.scopes = scope.split(separator: " ").map(String.init) }
        return result
    }

    private func replace(_ connection: ChatGPTConnection, select: Bool = false) throws {
        var updated = connections.filter { $0.id != connection.id }
        updated.append(connection)
        try persist(updated, selectedID: select ? connection.id : selectedID)
    }

    private func persist(_ updated: [ChatGPTConnection], selectedID: UUID?) throws {
        let data = try JSONEncoder().encode(ChatGPTVault(connections: updated, selectedID: selectedID))
        try save(String(decoding: data, as: UTF8.self))
        connections = updated
        self.selectedID = selectedID
    }

    private static func safeMessage(_ error: Error) -> String {
        if let error = error as? ChatGPTAuthError { return error.localizedDescription }
        if let error = error as? AssistantKeychain.KeychainError { return error.localizedDescription }
        return "ChatGPT could not complete the connection. Check your network and try again."
    }
}
