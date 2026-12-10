import CryptoKit
import Foundation
import Security

enum ChatGPTAuthError: LocalizedError {
    case invalidCallback, invalidIdentity, invalidTokens, disconnected, planPermissionRequired
    case cancelled, timedOut, browserUnavailable, requestFailed(Int)
    var errorDescription: String? {
        switch self {
        case .invalidCallback: "ChatGPT sign-in returned an invalid callback. Try signing in again."
        case .invalidIdentity: "ChatGPT identity verification failed. No credentials were accepted."
        case .invalidTokens: "ChatGPT returned an incomplete token response. Sign in again."
        case .disconnected: "Continue with ChatGPT in Settings, Spectra AI."
        case .planPermissionRequired: "This connection has not granted ChatGPT plan usage. Continue with ChatGPT to enable it."
        case .cancelled: "ChatGPT sign-in was cancelled."
        case .timedOut: "ChatGPT sign-in timed out. Try again."
        case .browserUnavailable: "The sign-in browser could not be opened."
        case .requestFailed(let status): "ChatGPT request failed (HTTP \(status)). Check your connection, account eligibility, and usage settings."
        }
    }
}

enum ChatGPTEncoding {
    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    static func decode(_ text: String) throws -> Data {
        guard !text.isEmpty, text.utf8.allSatisfy({
            (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95
        }) else { throw ChatGPTAuthError.invalidIdentity }
        var base = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        base += String(repeating: "=", count: (4 - base.count % 4) % 4)
        guard let data = Data(base64Encoded: base) else { throw ChatGPTAuthError.invalidIdentity }
        return data
    }

    static func random() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            throw ChatGPTAuthError.invalidTokens
        }
        return base64URL(Data(bytes))
    }

    static func form(_ values: [String: String]) -> Data {
        var components = URLComponents()
        components.queryItems = values.sorted { $0.key < $1.key }.map(URLQueryItem.init)
        return Data((components.percentEncodedQuery ?? "").replacingOccurrences(of: "+", with: "%2B").utf8)
    }
}

struct ChatGPTAuthorizationAttempt {
    let state: String
    let nonce: String
    let verifier: String
    let clientID: String?
    let redirectURI: URL

    init(clientID: String?, redirectURI: URL) throws {
        state = try ChatGPTEncoding.random()
        nonce = try ChatGPTEncoding.random()
        verifier = try ChatGPTEncoding.random()
        self.clientID = clientID
        self.redirectURI = redirectURI
    }

    func authorizationURL(hostID: String, idTokenHint: String? = nil) -> URL {
        var parts = URLComponents(string: "https://auth.openai.com/api/accounts/authorize")!
        var values = [
            "client_id": clientID ?? "dynamic_agent_client",
            "ext_agent_host_id": hostID, "response_type": "code",
            "redirect_uri": redirectURI.absoluteString,
            "scope": "openid profile email offline_access resource.invoke chatgpt.tokens.use.direct",
            "resource": "https://api.openai.com/v1", "state": state, "nonce": nonce,
            "code_challenge_method": "S256",
            "code_challenge": ChatGPTEncoding.base64URL(Data(SHA256.hash(data: Data(verifier.utf8)))),
        ]
        if clientID == nil { values["agent_name_hint"] = "Spectra" }
        if let idTokenHint { values["id_token_hint"] = idTokenHint }
        parts.queryItems = values.sorted { $0.key < $1.key }.map(URLQueryItem.init)
        return parts.url!
    }

    func callback(_ url: URL) throws -> (code: String, clientID: String) {
        guard url.scheme == redirectURI.scheme, url.host == redirectURI.host,
              url.port == redirectURI.port, url.path == redirectURI.path,
              url.user == nil, url.password == nil, url.fragment == nil,
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              Set(items.map(\.name)).count == items.count else { throw ChatGPTAuthError.invalidCallback }
        let values = Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
        guard values["state"] == state else { throw ChatGPTAuthError.invalidCallback }
        if values["error"] != nil { throw ChatGPTAuthError.cancelled }
        guard let code = values["code"], !code.isEmpty,
              let issued = values["client_id"] ?? clientID, !issued.isEmpty,
              issued != "dynamic_agent_client",
              clientID == nil || clientID == issued else { throw ChatGPTAuthError.invalidCallback }
        return (code, issued)
    }
}

struct ChatGPTVerifiedIdentity: Equatable {
    let subject: String
    let email: String?
}

/// Uses platform signature primitives. Only RS256 and ES256 signing keys are accepted;
/// no token-supplied URL or algorithm can select an alternate trust source.
enum ChatGPTIdentityVerifier {
    static func verify(_ jwt: String, jwks: Data, clientID: String, nonce: String?, now: Date = Date()) throws -> ChatGPTVerifiedIdentity {
        let parts = jwt.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3, jwt.utf8.count <= 65_536,
              let header = try JSONSerialization.jsonObject(with: ChatGPTEncoding.decode(parts[0])) as? [String: Any],
              let algorithm = header["alg"] as? String, ["RS256", "ES256"].contains(algorithm),
              let kid = header["kid"] as? String, !kid.isEmpty,
              header["crit"] == nil,
              let keySet = try JSONSerialization.jsonObject(with: jwks) as? [String: Any],
              let keys = keySet["keys"] as? [[String: Any]] else { throw ChatGPTAuthError.invalidIdentity }
        let candidates = keys.filter {
            $0["kid"] as? String == kid && ($0["use"] == nil || $0["use"] as? String == "sig")
                && ($0["alg"] == nil || $0["alg"] as? String == algorithm)
        }
        guard candidates.count == 1, let key = candidates.first else { throw ChatGPTAuthError.invalidIdentity }
        let signature = try ChatGPTEncoding.decode(parts[2])
        let message = Data((parts[0] + "." + parts[1]).utf8)
        if algorithm == "ES256" {
            guard key["kty"] as? String == "EC", key["crv"] as? String == "P-256",
                  let x = key["x"] as? String, let y = key["y"] as? String else { throw ChatGPTAuthError.invalidIdentity }
            let xData = try ChatGPTEncoding.decode(x), yData = try ChatGPTEncoding.decode(y)
            guard xData.count == 32, yData.count == 32 else { throw ChatGPTAuthError.invalidIdentity }
            let publicKey = try P256.Signing.PublicKey(x963Representation: Data([4]) + xData + yData)
            let signed = try P256.Signing.ECDSASignature(rawRepresentation: signature)
            guard publicKey.isValidSignature(signed, for: message) else { throw ChatGPTAuthError.invalidIdentity }
        } else {
            guard key["kty"] as? String == "RSA", let n = key["n"] as? String, let e = key["e"] as? String else {
                throw ChatGPTAuthError.invalidIdentity
            }
            let modulus = try ChatGPTEncoding.decode(n), exponent = try ChatGPTEncoding.decode(e)
            guard modulus.count >= 256, modulus.count <= 1024, exponent.count <= 8 else { throw ChatGPTAuthError.invalidIdentity }
            let encoded = der(0x30, derInteger(modulus) + derInteger(exponent))
            let attributes: [String: Any] = [kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
                                           kSecAttrKeyClass as String: kSecAttrKeyClassPublic]
            guard let publicKey = SecKeyCreateWithData(encoded as CFData, attributes as CFDictionary, nil),
                  SecKeyVerifySignature(publicKey, .rsaSignatureMessagePKCS1v15SHA256,
                                        message as CFData, signature as CFData, nil) else { throw ChatGPTAuthError.invalidIdentity }
        }
        guard let claims = try JSONSerialization.jsonObject(with: ChatGPTEncoding.decode(parts[1])) as? [String: Any],
              claims["iss"] as? String == "https://auth.openai.com",
              let sub = claims["sub"] as? String, !sub.isEmpty,
              let expiry = claims["exp"] as? Double, expiry.isFinite, expiry > now.timeIntervalSince1970 - 5,
              let issued = claims["iat"] as? Double, issued.isFinite, issued <= now.timeIntervalSince1970 + 5,
              expiry > issued else { throw ChatGPTAuthError.invalidIdentity }
        let audiences = (claims["aud"] as? [String]) ?? (claims["aud"] as? String).map { [$0] } ?? []
        guard audiences.contains(clientID),
              (audiences.count <= 1 || claims["azp"] as? String == clientID),
              (claims["azp"] == nil || claims["azp"] as? String == clientID),
              (nonce == nil || claims["nonce"] as? String == nonce) else { throw ChatGPTAuthError.invalidIdentity }
        if let notBefore = claims["nbf"] as? Double, notBefore > now.timeIntervalSince1970 + 5 {
            throw ChatGPTAuthError.invalidIdentity
        }
        return ChatGPTVerifiedIdentity(subject: sub, email: claims["email"] as? String)
    }

    private static func derInteger(_ data: Data) -> Data {
        let bytes = Data(data.drop(while: { $0 == 0 }))
        return der(0x02, (bytes.first.map { $0 >= 128 } == true ? Data([0]) : Data()) + bytes)
    }

    private static func der(_ tag: UInt8, _ content: Data) -> Data {
        var length = content.count
        var bytes: [UInt8] = []
        repeat { bytes.insert(UInt8(length & 255), at: 0); length >>= 8 } while length > 0
        let prefix = content.count < 128 ? [UInt8(content.count)] : [0x80 | UInt8(bytes.count)] + bytes
        return Data([tag] + prefix) + content
    }
}

/// No cookies, cache, redirects, or provider error bodies containing credentials.
enum ChatGPTHTTP {
    static func data(_ request: URLRequest) async throws -> Data {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.timeoutIntervalForResource = 60
        let session = URLSession(configuration: config, delegate: AssistantRedirectBlocker(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(for: request)
        guard let response = response as? HTTPURLResponse else { throw ChatGPTAuthError.invalidTokens }
        guard (200..<300).contains(response.statusCode) else { throw ChatGPTAuthError.requestFailed(response.statusCode) }
        var data = Data()
        for try await byte in bytes {
            guard data.count < 1_048_576 else { throw ChatGPTAuthError.invalidTokens }
            data.append(byte)
        }
        return data
    }

    static func formRequest(url: URL, values: [String: String]) -> URLRequest {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = ChatGPTEncoding.form(values)
        return request
    }
}
