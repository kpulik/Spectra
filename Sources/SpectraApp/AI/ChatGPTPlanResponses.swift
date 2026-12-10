import Foundation

/// Request and response contract for OpenAI's ChatGPT plan usage preview. Authentication
/// and user consent are intentionally separate; this is not an API-key provider.
enum ChatGPTPlanResponses {
    static func request(model: String, accessToken: String, question: String, context: String) throws -> URLRequest {
        let model = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !model.isEmpty, !accessToken.isEmpty else { throw AssistantProviderError.invalidResponse }
        var request = URLRequest(url: URL(string: "https://api.openai.com/v1/responses")!,
                                 cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        let body: [String: Any] = [
            "model": model,
            "instructions": AssistantInstructions.readOnly,
            "input": [["role": "user", "content": assistantUserPrompt(question: question, context: context)]],
            "store": false,
            "stream": true,
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.prettyPrinted, .sortedKeys])
        return request
    }

    /// Accept only a completed event; partial or failed streams must never look successful.
    static func decodeStream(_ data: Data) throws -> String {
        guard data.count <= AssistantRemoteClient.maximumResponseBytes,
              let stream = String(data: data, encoding: .utf8) else {
            throw AssistantProviderError.invalidResponse
        }
        var text = ""
        var completed = false
        for frame in stream.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n\n") {
            let lines = frame.components(separatedBy: "\n")
            let payload = lines.filter { $0.hasPrefix("data:") }.map {
                String($0.dropFirst(5)).trimmingCharacters(in: .whitespaces)
            }.joined(separator: "\n")
            guard !payload.isEmpty, payload != "[DONE]" else { continue }
            guard let bytes = payload.data(using: .utf8),
                  let event = try JSONSerialization.jsonObject(with: bytes) as? [String: Any],
                  let type = event["type"] as? String else { throw AssistantProviderError.invalidResponse }
            switch type {
            case "response.output_text.delta":
                guard let delta = event["delta"] as? String, !completed else { throw AssistantProviderError.invalidResponse }
                text += delta
            case "response.completed":
                guard !completed, let response = event["response"] as? [String: Any],
                      response["status"] as? String == "completed" else { throw AssistantProviderError.invalidResponse }
                completed = true
            case "response.failed", "response.incomplete", "error":
                throw AssistantProviderError.server("ChatGPT plan request did not complete. Check the account and usage limits.")
            default: break
            }
        }
        let result = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard completed, !result.isEmpty else { throw AssistantProviderError.invalidResponse }
        return result
    }
}
