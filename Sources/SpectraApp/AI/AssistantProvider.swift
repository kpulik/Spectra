import Foundation
import Observation
import Security

enum AssistantProvider: String, Codable, CaseIterable, Identifiable {
    case appleIntelligence, chatGPTSubscription, openAI, anthropic, openAICompatible, anthropicCompatible

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .appleIntelligence: "Apple Intelligence"
        case .chatGPTSubscription: "ChatGPT subscription"
        case .openAI: "OpenAI API"
        case .anthropic: "Anthropic"
        case .openAICompatible: "OpenAI-compatible"
        case .anthropicCompatible: "Anthropic-compatible"
        }
    }

    var defaultBaseURL: String {
        switch self {
        case .appleIntelligence: ""
        case .openAI, .chatGPTSubscription: "https://api.openai.com/v1"
        case .anthropic: "https://api.anthropic.com/v1"
        case .openAICompatible, .anthropicCompatible: ""
        }
    }

    var requiresAPIKey: Bool { self != .appleIntelligence && self != .chatGPTSubscription }

    var requiresCustomBaseURL: Bool {
        self == .openAICompatible || self == .anthropicCompatible
    }

    var usesAnthropicMessagesAPI: Bool {
        self == .anthropic || self == .anthropicCompatible
    }
}

struct AssistantSettings: Codable, Equatable {
    var provider: AssistantProvider = .appleIntelligence
    var model = ""
    var baseURL = ""

    var resolvedBaseURL: String {
        guard provider.requiresCustomBaseURL else { return provider.defaultBaseURL }
        let trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? provider.defaultBaseURL : trimmed
    }
}

@MainActor
@Observable
final class AssistantSettingsStore {
    private static let key = "com.spectra.assistant-settings"

    var values: AssistantSettings {
        didSet {
            guard values != oldValue,
                  let data = try? JSONEncoder().encode(values) else { return }
            UserDefaults.standard.set(data, forKey: Self.key)
        }
    }

    init() {
        if let data = UserDefaults.standard.data(forKey: Self.key),
           let saved = try? JSONDecoder().decode(AssistantSettings.self, from: data) {
            values = saved
        } else {
            values = AssistantSettings()
        }
    }
}

enum AssistantKeychain {
    private static let service = "com.spectra.assistant"

    static func apiKey(for provider: AssistantProvider) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: provider.rawValue,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func save(_ key: String, for provider: AssistantProvider) throws {
        let data = Data(key.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: provider.rawValue,
        ]
        let attributes = [kSecValueData as String: data]
        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var add = query
            add[kSecValueData as String] = data
            add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            let addStatus = SecItemAdd(add as CFDictionary, nil)
            guard addStatus == errSecSuccess else { throw KeychainError.status(addStatus) }
        } else if status != errSecSuccess {
            throw KeychainError.status(status)
        }
    }

    static func remove(for provider: AssistantProvider) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: provider.rawValue,
        ]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainError.status(status)
        }
    }

    enum KeychainError: LocalizedError {
        case status(OSStatus)
        var errorDescription: String? {
            switch self {
            case let .status(value): "macOS Keychain error \(value)"
            }
        }
    }
}

enum AssistantProviderError: LocalizedError {
    case invalidBaseURL
    case invalidResponse
    case server(String)

    var errorDescription: String? {
        switch self {
        case .invalidBaseURL: "Use HTTPS for remote providers. HTTP is allowed only for localhost, 127.0.0.1, or [::1]. URLs cannot contain credentials, a query, or a fragment."
        case .invalidResponse: "The provider returned an unsupported response."
        case let .server(message): message
        }
    }
}

enum AssistantEndpoint {
    static func url(baseURL: String, path: String) throws -> URL {
        let trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parts = URLComponents(string: trimmed),
              let scheme = parts.scheme?.lowercased(),
              let host = parts.host?.lowercased(), !host.isEmpty,
              parts.user == nil, parts.password == nil,
              parts.query == nil, parts.fragment == nil,
              parts.port.map({ (1...65535).contains($0) }) ?? true,
              scheme == "https" || (scheme == "http" && isLoopback(host)),
              let base = parts.url else { throw AssistantProviderError.invalidBaseURL }
        return base.appendingPathComponent(path)
    }

    private static func isLoopback(_ host: String) -> Bool {
        // Exact names only. Do not allow suffix matches, shorthand IPv4, or DNS aliases.
        ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host)
    }
}
