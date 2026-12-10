import Foundation

/// The exact request body shown for consent is the body transmitted. Credentials are
/// headers and are never included in the preview, transcript, or provider errors.
enum AssistantRemoteClient {
    static let maximumResponseBytes = 1_048_576

    static func request(settings: AssistantSettings, apiKey: String,
                        question: String, context: String) throws -> URLRequest {
        let anthropic = settings.provider.usesAnthropicMessagesAPI
        let url = try AssistantEndpoint.url(
            baseURL: settings.resolvedBaseURL,
            path: anthropic ? "messages" : "chat/completions"
        )
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData,
                                 timeoutInterval: 60)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let prompt = assistantUserPrompt(question: question, context: context)
        var body: [String: Any] = ["model": settings.model.trimmingCharacters(in: .whitespacesAndNewlines)]
        if anthropic {
            request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
            request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
            body["system"] = AssistantInstructions.readOnly
            body["max_tokens"] = 1_024
            body["messages"] = [["role": "user", "content": prompt]]
        } else {
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
            body["messages"] = [
                ["role": "system", "content": AssistantInstructions.readOnly],
                ["role": "user", "content": prompt],
            ]
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.prettyPrinted, .sortedKeys])
        return request
    }

    static func send(_ request: URLRequest, provider: AssistantProvider) async throws -> String {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.timeoutIntervalForResource = 60
        let session = URLSession(configuration: configuration,
                                 delegate: AssistantRedirectBlocker(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else { throw AssistantProviderError.invalidResponse }
        // Do not display arbitrary error bodies: a provider can echo the key or telemetry.
        guard (200..<300).contains(http.statusCode) else {
            throw AssistantProviderError.server("Provider request failed (HTTP \(http.statusCode)). Redirects are not followed. Check the endpoint, model, and key in Settings.")
        }
        var data = Data()
        for try await byte in bytes {
            guard data.count < maximumResponseBytes else {
                throw AssistantProviderError.server("The provider response exceeded the 1 MiB safety limit.")
            }
            data.append(byte)
        }
        return try decode(data, provider: provider)
    }

    static func decode(_ data: Data, provider: AssistantProvider) throws -> String {
        if provider == .chatGPTSubscription { return try ChatGPTPlanResponses.decodeStream(data) }
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw AssistantProviderError.invalidResponse
        }
        let text: String?
        if provider.usesAnthropicMessagesAPI {
            text = (object["content"] as? [[String: Any]])?.compactMap {
                $0["type"] as? String == "text" ? $0["text"] as? String : nil
            }.joined()
        } else {
            let choice = (object["choices"] as? [[String: Any]])?.first
            text = (choice?["message"] as? [String: Any])?["content"] as? String
        }
        guard let result = text?.trimmingCharacters(in: .whitespacesAndNewlines), !result.isEmpty else {
            throw AssistantProviderError.invalidResponse
        }
        return result
    }
}

/// Even same-host redirects require a fresh preview. No request or key is forwarded to
/// a URL other than the one the user saw and approved.
final class AssistantRedirectBlocker: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
