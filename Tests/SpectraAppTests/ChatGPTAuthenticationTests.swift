import CryptoKit
import Foundation
import Security
import XCTest
@testable import SpectraApp

final class ChatGPTAuthenticationTests: XCTestCase {
    func testAuthorizationUsesSeparateRegistrationAndFreshSecrets() throws {
        let redirect = URL(string: "http://127.0.0.1:54321/auth/callback")!
        let first = try ChatGPTAuthorizationAttempt(clientID: nil, redirectURI: redirect)
        let second = try ChatGPTAuthorizationAttempt(clientID: nil, redirectURI: redirect)
        XCTAssertNotEqual(first.state, second.state)
        XCTAssertNotEqual(first.nonce, second.nonce)
        XCTAssertNotEqual(first.verifier, second.verifier)
        let parts = try XCTUnwrap(URLComponents(url: first.authorizationURL(hostID: "urn:uuid:test"), resolvingAgainstBaseURL: false))
        let query = Dictionary(uniqueKeysWithValues: parts.queryItems!.map { ($0.name, $0.value!) })
        XCTAssertEqual(query["client_id"], "dynamic_agent_client")
        XCTAssertEqual(query["agent_name_hint"], "Spectra")
        XCTAssertEqual(query["redirect_uri"], redirect.absoluteString)
        XCTAssertEqual(query["code_challenge_method"], "S256")
        XCTAssertTrue(query["scope"]!.contains("chatgpt.tokens.use.direct"))
        XCTAssertFalse(first.authorizationURL(hostID: "urn:uuid:test").absoluteString.contains(first.verifier))
    }

    func testCallbackRejectsForgeryDuplicatesWrongRegistrationAndWrongPath() throws {
        let redirect = URL(string: "http://127.0.0.1:54321/auth/callback")!
        let attempt = try ChatGPTAuthorizationAttempt(clientID: "oaiapp_saved", redirectURI: redirect)
        func callback(_ query: String, path: String = "/auth/callback") -> URL {
            URL(string: "http://127.0.0.1:54321\(path)?\(query)")!
        }
        let valid = "state=\(attempt.state)&code=code"
        XCTAssertEqual(try attempt.callback(callback(valid)).clientID, "oaiapp_saved")
        XCTAssertThrowsError(try attempt.callback(callback("state=forged&code=code")))
        XCTAssertThrowsError(try attempt.callback(callback(valid + "&state=" + attempt.state)))
        XCTAssertThrowsError(try attempt.callback(callback(valid + "&client_id=oaiapp_other")))
        XCTAssertThrowsError(try attempt.callback(callback(valid, path: "/callback")))
        XCTAssertThrowsError(try attempt.callback(callback("state=forged&error=access_denied")))
        XCTAssertThrowsError(try attempt.callback(callback("state=\(attempt.state)&error=access_denied"))) { error in
            guard case ChatGPTAuthError.cancelled = error else { return XCTFail("Expected consent cancellation") }
        }
        let fresh = try ChatGPTAuthorizationAttempt(clientID: nil, redirectURI: redirect)
        XCTAssertThrowsError(try fresh.callback(callback("state=\(fresh.state)&code=code")))
        XCTAssertThrowsError(try fresh.callback(callback("state=\(fresh.state)&code=code&client_id=dynamic_agent_client")))
    }

    func testFormEncodingPreservesPlusAndAmpersandInCredentials() throws {
        let data = ChatGPTEncoding.form(["token": "a+b&c=d /?"])
        let query = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(query.contains("%2B"))
        let decoded = URLComponents(string: "https://example.invalid/?" + query)?.queryItems?.first?.value
        XCTAssertEqual(decoded, "a+b&c=d /?")
    }

    func testSignedIdentityRejectsTamperingAndIncorrectClaims() throws {
        let key = P256.Signing.PrivateKey()
        let raw = key.publicKey.x963Representation
        let jwks = try JSONSerialization.data(withJSONObject: ["keys": [[
            "kty": "EC", "crv": "P-256", "kid": "test", "alg": "ES256", "use": "sig",
            "x": ChatGPTEncoding.base64URL(raw.subdata(in: 1..<33)),
            "y": ChatGPTEncoding.base64URL(raw.subdata(in: 33..<65)),
        ]]])
        let now = Date()
        var claims: [String: Any] = ["iss": "https://auth.openai.com", "sub": "account", "aud": "oaiapp_test",
                                     "nonce": "test-nonce", "exp": now.timeIntervalSince1970 + 300,
                                     "iat": now.timeIntervalSince1970 - 5]
        func signed(_ values: [String: Any]) throws -> String {
            let header = ChatGPTEncoding.base64URL(Data(#"{"alg":"ES256","kid":"test"}"#.utf8))
            let body = ChatGPTEncoding.base64URL(try JSONSerialization.data(withJSONObject: values))
            let payload = header + "." + body
            return payload + "." + ChatGPTEncoding.base64URL(try key.signature(for: Data(payload.utf8)).rawRepresentation)
        }
        let valid = try signed(claims)
        XCTAssertEqual(try ChatGPTIdentityVerifier.verify(valid, jwks: jwks, clientID: "oaiapp_test", nonce: "test-nonce").subject, "account")
        XCTAssertThrowsError(try ChatGPTIdentityVerifier.verify(valid, jwks: jwks, clientID: "oaiapp_other", nonce: "test-nonce"))
        XCTAssertThrowsError(try ChatGPTIdentityVerifier.verify(valid, jwks: jwks, clientID: "oaiapp_test", nonce: "wrong"))
        let parts = valid.split(separator: ".").map(String.init)
        let forged = parts[0] + "." + ChatGPTEncoding.base64URL(Data(#"{"sub":"attacker"}"#.utf8)) + "." + parts[2]
        XCTAssertThrowsError(try ChatGPTIdentityVerifier.verify(forged, jwks: jwks, clientID: "oaiapp_test", nonce: "test-nonce"))
        claims["exp"] = now.timeIntervalSince1970 - 60
        XCTAssertThrowsError(try ChatGPTIdentityVerifier.verify(signed(claims), jwks: jwks, clientID: "oaiapp_test", nonce: "test-nonce"))
    }

    func testRSASignatureIsVerifiedUsingPublishedKeyMaterial() throws {
        let attributes: [String: Any] = [kSecAttrKeyType as String: kSecAttrKeyTypeRSA, kSecAttrKeySizeInBits as String: 2048]
        let key = try XCTUnwrap(SecKeyCreateRandomKey(attributes as CFDictionary, nil))
        let publicKey = try XCTUnwrap(SecKeyCopyPublicKey(key))
        let exported = try XCTUnwrap(SecKeyCopyExternalRepresentation(publicKey, nil) as Data?)
        let bytes = Array(exported)
        var cursor = 0
        func length() -> Int {
            let first = Int(bytes[cursor]); cursor += 1
            if first < 128 { return first }
            var result = 0
            for _ in 0..<(first & 127) { result = (result << 8) | Int(bytes[cursor]); cursor += 1 }
            return result
        }
        XCTAssertEqual(bytes[cursor], 0x30); cursor += 1
        _ = length()
        XCTAssertEqual(bytes[cursor], 0x02); cursor += 1
        let modulusLength = length()
        let modulus = Data(bytes[cursor..<(cursor + modulusLength)]).drop(while: { $0 == 0 })
        cursor += modulusLength
        XCTAssertEqual(bytes[cursor], 0x02); cursor += 1
        let exponentLength = length()
        let exponent = Data(bytes[cursor..<(cursor + exponentLength)])
        let keys = try JSONSerialization.data(withJSONObject: ["keys": [["kty": "RSA", "kid": "rsa-test", "alg": "RS256",
            "n": ChatGPTEncoding.base64URL(Data(modulus)), "e": ChatGPTEncoding.base64URL(exponent)]]])
        let header = ChatGPTEncoding.base64URL(Data(#"{"alg":"RS256","kid":"rsa-test"}"#.utf8))
        let body = ChatGPTEncoding.base64URL(try JSONSerialization.data(withJSONObject: [
            "iss": "https://auth.openai.com", "sub": "rsa-account", "aud": "oaiapp_test", "nonce": "nonce",
            "exp": Date().timeIntervalSince1970 + 300, "iat": Date().timeIntervalSince1970 - 5,
        ]))
        let message = header + "." + body
        let signature = try XCTUnwrap(SecKeyCreateSignature(key, .rsaSignatureMessagePKCS1v15SHA256, Data(message.utf8) as CFData, nil) as Data?)
        let token = message + "." + ChatGPTEncoding.base64URL(signature)
        XCTAssertEqual(try ChatGPTIdentityVerifier.verify(token, jwks: keys, clientID: "oaiapp_test", nonce: "nonce").subject, "rsa-account")
    }
}

@MainActor
final class ChatGPTSubscriptionTests: XCTestCase {
    func testLoopbackRejectsWrongHostAndNonCallbackRequests() {
        let redirect = URL(string: "http://127.0.0.1:54321/auth/callback")!
        XCTAssertNotNil(ChatGPTLoopback.callbackURL(request: "GET /auth/callback?state=test HTTP/1.1\r\nHost: 127.0.0.1:54321\r\n\r\n", redirectURI: redirect))
        XCTAssertNil(ChatGPTLoopback.callbackURL(request: "GET /auth/callback?state=test HTTP/1.1\r\nHost: attacker.invalid\r\n\r\n", redirectURI: redirect))
        XCTAssertNil(ChatGPTLoopback.callbackURL(request: "POST /auth/callback?state=test HTTP/1.1\r\nHost: 127.0.0.1:54321\r\n\r\n", redirectURI: redirect))
        XCTAssertNil(ChatGPTLoopback.callbackURL(request: "GET /other?state=test HTTP/1.1\r\nHost: 127.0.0.1:54321\r\n\r\n", redirectURI: redirect))
    }
    private func saved(_ connection: ChatGPTConnection) throws -> String {
        let encoded = try JSONEncoder().encode(connection)
        let object = try JSONSerialization.jsonObject(with: encoded)
        return String(decoding: try JSONSerialization.data(withJSONObject: ["connections": [object], "selectedID": connection.id.uuidString]), as: UTF8.self)
    }

    func testProviderHasSeparateIdentityAndNeedsNoAPIKey() {
        XCTAssertNotEqual(AssistantProvider.chatGPTSubscription, .openAI)
        XCTAssertFalse(AssistantProvider.chatGPTSubscription.requiresAPIKey)
        XCTAssertFalse(AssistantProvider.chatGPTSubscription.requiresCustomBaseURL)
        XCTAssertTrue(AssistantProvider.openAI.requiresAPIKey)
    }

    func testModelCatalogUsesAccountSlugsAndVisibility() throws {
        let data = Data(#"{"models":[{"slug":"allowed","display_name":"Available","visibility":"list"},{"slug":"hidden","display_name":"Hidden","visibility":"hide"}]}"#.utf8)
        XCTAssertEqual(try ChatGPTSubscription.decodeModels(data).map(\.slug), ["allowed"])
    }

    func testConcurrentTokenRequestsRefreshOnceAndPersistRotation() async throws {
        let connection = ChatGPTConnection(id: UUID(), clientID: "oaiapp_test", subject: "account",
            accessToken: "expired", refreshToken: "old-refresh", expiresAt: Date(timeIntervalSince1970: 1),
            scopes: ["chatgpt.tokens.use.direct"])
        let text = try saved(connection)
        var refreshes = 0
        var stored = ""
        let store = ChatGPTSubscription(load: { text }, save: { stored = $0 }, requestData: { request in
            refreshes += 1
            XCTAssertEqual(request.url?.absoluteString, "https://auth.openai.com/api/accounts/oauth/token")
            let form = String(decoding: request.httpBody!, as: UTF8.self)
            XCTAssertFalse(form.contains("dynamic_agent_client"))
            XCTAssertTrue(form.contains("oaiapp_test"))
            await Task.yield()
            return Data(#"{"access_token":"renewed","refresh_token":"rotated","token_type":"Bearer","expires_in":3600}"#.utf8)
        })
        async let first = store.accessToken(for: connection.id)
        async let second = store.accessToken(for: connection.id)
        let tokens = try await [first, second]
        XCTAssertEqual(tokens, ["renewed", "renewed"])
        XCTAssertEqual(refreshes, 1)
        XCTAssertTrue(stored.contains("rotated"))
        XCTAssertEqual(store.selected?.refreshToken, "rotated")
    }

    func testIdentityWithoutPlanPermissionCannotObtainToken() async throws {
        let connection = ChatGPTConnection(id: UUID(), clientID: "oaiapp_test", subject: "account", scopes: ["openid"])
        let text = try saved(connection)
        let store = ChatGPTSubscription(load: { text }, save: { _ in }, requestData: { _ in
            XCTFail("No inference or refresh without the plan grant")
            return Data()
        })
        XCTAssertFalse(store.canUsePlan)
        do { _ = try await store.accessToken(for: connection.id); XCTFail("Expected refusal") }
        catch { XCTAssertTrue(error is ChatGPTAuthError) }
    }

    func testPlanRequestWaitsForReviewAndAccountSwitchInvalidatesApproval() async throws {
        let first = ChatGPTConnection(id: UUID(), clientID: "client-a", subject: "account-a", accessToken: "token-a",
            expiresAt: Date().addingTimeInterval(3600), scopes: ["chatgpt.tokens.use.direct"])
        let second = ChatGPTConnection(id: UUID(), clientID: "client-b", subject: "account-b", accessToken: "token-b",
            expiresAt: Date().addingTimeInterval(3600), scopes: ["chatgpt.tokens.use.direct"])
        let list = try JSONSerialization.jsonObject(with: JSONEncoder().encode([first, second]))
        let text = String(decoding: try JSONSerialization.data(withJSONObject: ["connections": list, "selectedID": first.id.uuidString]), as: UTF8.self)
        let store = ChatGPTSubscription(load: { text }, save: { _ in })
        var sends = 0
        let assistant = SpectraAssistant(keyLookup: { _ in XCTFail("Subscription must not use an API key"); return nil },
            remoteSend: { _, _ in sends += 1; return "answer" }, subscription: store)
        assistant.refreshAvailability(settings: AssistantSettings(provider: .chatGPTSubscription, model: "account-model"))
        let context = AssistantContextSnapshot(text: "CPU 10%", relatedProcesses: [])
        await assistant.send("Explain this load", context: context)
        XCTAssertNotNil(assistant.pendingRequest)
        XCTAssertEqual(sends, 0)
        try store.select(second.id)
        await assistant.confirmPendingRequest()
        XCTAssertEqual(sends, 0)
        XCTAssertNotNil(assistant.errorMessage)
    }

    func testApprovedRequestUsesSelectedTokenAndExactlyTheReviewedBody() async throws {
        let connection = ChatGPTConnection(id: UUID(), clientID: "client-a", subject: "account-a", accessToken: "plan-token",
            expiresAt: Date().addingTimeInterval(3600), scopes: ["chatgpt.tokens.use.direct"])
        let text = try saved(connection)
        let store = ChatGPTSubscription(load: { text }, save: { _ in })
        var received: URLRequest?
        let assistant = SpectraAssistant(keyLookup: { _ in nil }, remoteSend: { request, provider in
            XCTAssertEqual(provider, .chatGPTSubscription)
            received = request
            return "Explanation"
        }, subscription: store)
        assistant.refreshAvailability(settings: AssistantSettings(provider: .chatGPTSubscription, model: "account-model"))
        await assistant.send("Explain this load", context: AssistantContextSnapshot(text: "CPU 10%", relatedProcesses: []))
        let reviewed = try XCTUnwrap(assistant.pendingRequest?.request.httpBody)
        XCTAssertNil(received)
        await assistant.confirmPendingRequest()
        XCTAssertEqual(received?.httpBody, reviewed)
        XCTAssertEqual(received?.value(forHTTPHeaderField: "Authorization"), "Bearer plan-token")
        XCTAssertEqual(assistant.messages.last?.text, "Explanation")
    }

    func testSignOutRejectsForeignRevocationEndpointAndClearsLocalTokens() async throws {
        let connection = ChatGPTConnection(id: UUID(), clientID: "client-a", subject: "account-a", accessToken: "plan-token",
            refreshToken: "refresh-secret", expiresAt: Date().addingTimeInterval(3600), scopes: ["chatgpt.tokens.use.direct"])
        let text = try saved(connection)
        var requests = 0
        var savedText = ""
        let store = ChatGPTSubscription(load: { text }, save: { savedText = $0 }, requestData: { request in
            requests += 1
            XCTAssertEqual(request.url?.host, "auth.openai.com")
            XCTAssertNil(request.httpBody)
            return Data(#"{"issuer":"https://auth.openai.com","revocation_endpoint":"https://attacker.invalid/revoke"}"#.utf8)
        })
        await store.signOut()
        XCTAssertEqual(requests, 1)
        XCTAssertFalse(store.canUsePlan)
        XCTAssertFalse(savedText.contains("refresh-secret"))
        XCTAssertFalse(savedText.contains("plan-token"))
        XCTAssertNotNil(store.errorMessage)
    }

    func testLoopbackSignInVerifiesIdentityAndLoadsAccountModels() async throws {
        let signer = ChatGPTTestSigner()
        var nonce = ""
        var stored = ""
        let store = ChatGPTSubscription(load: { nil }, save: { stored = $0 }, requestData: { request in
            if request.url?.path == "/.well-known/jwks.json" { return try signer.jwks() }
            if request.url?.path == "/v1/models" {
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer plan-token")
                return Data(#"{"models":[{"slug":"account-model","display_name":"Account model","visibility":"list"}]}"#.utf8)
            }
            XCTAssertEqual(request.url?.path, "/api/accounts/oauth/token")
            let token = try signer.token(nonce: nonce)
            return try JSONSerialization.data(withJSONObject: ["access_token": "plan-token", "refresh_token": "refresh-token",
                "id_token": token, "token_type": "Bearer", "expires_in": 3600,
                "scope": "openid chatgpt.tokens.use.direct"])
        })
        await store.signIn(openBrowser: { url in
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!
            let values = Dictionary(uniqueKeysWithValues: query.map { ($0.name, $0.value!) })
            nonce = values["nonce"]!
            var callback = URLComponents(string: values["redirect_uri"]!)!
            callback.queryItems = [URLQueryItem(name: "state", value: values["state"]!),
                                   URLQueryItem(name: "code", value: "test-code"),
                                   URLQueryItem(name: "client_id", value: "oaiapp_test")]
            Task { @MainActor in
                do {
                    let (_, response) = try await URLSession.shared.data(from: callback.url!)
                    XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
                } catch { XCTFail("Loopback callback failed"); store.cancelSignIn() }
            }
            return true
        })
        XCTAssertNil(store.errorMessage)
        XCTAssertTrue(store.canUsePlan)
        XCTAssertEqual(store.selected?.subject, "test-account")
        XCTAssertEqual(store.selected?.model, "account-model")
        XCTAssertTrue(stored.contains("oaiapp_test"))
    }
}

private struct ChatGPTTestSigner {
    let key = P256.Signing.PrivateKey()

    func jwks() throws -> Data {
        let raw = key.publicKey.x963Representation
        return try JSONSerialization.data(withJSONObject: ["keys": [[
            "kty": "EC", "crv": "P-256", "kid": "test", "alg": "ES256",
            "x": ChatGPTEncoding.base64URL(raw.subdata(in: 1..<33)),
            "y": ChatGPTEncoding.base64URL(raw.subdata(in: 33..<65)),
        ]]])
    }

    func token(nonce: String) throws -> String {
        let header = ChatGPTEncoding.base64URL(Data(#"{"alg":"ES256","kid":"test"}"#.utf8))
        let body = ChatGPTEncoding.base64URL(try JSONSerialization.data(withJSONObject: [
            "iss": "https://auth.openai.com", "sub": "test-account", "aud": "oaiapp_test", "nonce": nonce,
            "exp": Date().timeIntervalSince1970 + 300, "iat": Date().timeIntervalSince1970 - 5,
        ]))
        let payload = header + "." + body
        return payload + "." + ChatGPTEncoding.base64URL(try key.signature(for: Data(payload.utf8)).rawRepresentation)
    }
}
