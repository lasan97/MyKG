import Foundation
import Security
import CryptoKit

private final class MemoryAuthVault: ChatGPTAuthVault {
    private(set) var data: Data?
    func read() throws -> Data? { data }
    func write(_ data: Data) throws { self.data = data }
}

private func base64URL(_ data: Data) -> String {
    data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
        .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
}

private func fields(_ items: [URLQueryItem]?) -> [String: String] {
    Dictionary(uniqueKeysWithValues: (items ?? []).map { ($0.name, $0.value ?? "") })
}

private func form(_ request: URLRequest) -> [String: String] {
    var components = URLComponents()
    components.percentEncodedQuery = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
        .replacingOccurrences(of: "+", with: "%20")
    return fields(components.queryItems)
}

private struct SigningKey {
    let key: SecKey
    let jwk: [String: String]

    init() {
        let attributes: [CFString: Any] = [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeySizeInBits: 2048,
                                             kSecUseDataProtectionKeychain: true, kSecAttrIsPermanent: false]
        key = SecKeyCreateRandomKey(attributes as CFDictionary, nil)!
        let publicKey = SecKeyCopyPublicKey(key)!
        let der = SecKeyCopyExternalRepresentation(publicKey, nil)! as Data
        // Security exports an RSA public key as a PKCS#1 sequence of two DER integers.
        let bytes = [UInt8](der)
        var position = 0
        func length(for tag: UInt8) -> Int {
            precondition(bytes[position] == tag)
            let first = Int(bytes[position + 1])
            position += 2
            if first < 128 { return first }
            let count = first - 128
            precondition((1...4).contains(count))
            var length = 0
            for _ in 0..<count {
                length = length * 256 + Int(bytes[position])
                position += 1
            }
            return length
        }
        func integer() -> String {
            let count = length(for: 0x02)
            let value = bytes[position..<(position + count)].drop(while: { $0 == 0 })
            position += count
            return base64URL(Data(value))
        }
        let sequence = length(for: 0x30)
        precondition(sequence == bytes.count - position)
        jwk = ["kty": "RSA", "alg": "RS256", "use": "sig", "kid": "test-key", "n": integer(), "e": integer()]
    }

    func sign(_ claims: [String: Any]) throws -> String {
        let header = try JSONSerialization.data(withJSONObject: ["alg": "RS256", "typ": "JWT", "kid": "test-key"])
        let payload = try JSONSerialization.data(withJSONObject: claims)
        let body = base64URL(header) + "." + base64URL(payload)
        let signature = SecKeyCreateSignature(key, .rsaSignatureMessagePKCS1v15SHA256, Data(body.utf8) as CFData, nil)!
        return body + "." + base64URL(signature as Data)
    }
}

@MainActor
private final class AuthorizationServer {
    enum Fault: CaseIterable { case badState, differentPort, repeatedCode, badIssuer, badNonce, badAudience, badSignature }
    let vault = MemoryAuthVault()
    let signingKey = SigningKey()
    let otherKey = SigningKey()
    let issuer = "https://auth.openai.com"
    let redirect = URL(string: "http://127.0.0.1:49001/auth/callback")!
    var fault: Fault?
    var codeExchanges = 0
    var refreshTokens = [String]()
    var revocations = [[String: String]]()
    var query = [String: String]()
    var tokenLifetime = 3600
    var subject = "user-a"
    var registration = "profile-a"
    var allowsSharing = true
    var rejectsRefresh = false
    var onRefresh: (() -> Void)?
    var finishRefresh: CheckedContinuation<Void, Never>?

    func browser(_ authorizationURL: (URL) -> URL) throws -> (redirect: URL, callback: URL) {
        let url = authorizationURL(redirect)
        let authorization = URLComponents(url: url, resolvingAgainstBaseURL: false)!
        precondition(authorization.scheme == "https" && authorization.host == "auth.openai.com")
        query = fields(authorization.queryItems)
        let scopes = Set(query["scope"]!.split(separator: " ").map(String.init))
        precondition(scopes == ["openid", "email", "profile", "offline_access", "resource.invoke", "chatgpt.tokens.use.direct"])
        precondition(query["ext_agent_host_id"]?.hasPrefix("urn:uuid:") == true)
        precondition(query["resource"] == "https://api.openai.com/v1")
        precondition(query["response_type"] == "code")
        precondition(query["redirect_uri"] == redirect.absoluteString)
        precondition(query["code_challenge_method"] == "S256")
        precondition(query["nonce"]?.isEmpty == false && query["state"]?.isEmpty == false)
        var callback = URLComponents(url: redirect, resolvingAgainstBaseURL: false)!
        if fault == .differentPort { callback.port = 49002 }
        callback.queryItems = [URLQueryItem(name: "code", value: "test/code+42"),
                               URLQueryItem(name: "state", value: fault == .badState ? "different-state" : query["state"])]
        if query["client_id"] == "dynamic_agent_client" {
            callback.queryItems?.append(URLQueryItem(name: "client_id", value: registration))
        } else {
            precondition(query["client_id"] == registration)
        }
        if fault == .repeatedCode { callback.queryItems?.append(URLQueryItem(name: "code", value: "extra-code")) }
        return (redirect, callback.url!)
    }

    func tokenResponse() throws -> [String: Any] {
        let now = Int(Date().timeIntervalSince1970)
        let claims: [String: Any] = ["iss": fault == .badIssuer ? "https://other.invalid" : issuer,
                                     "sub": subject, "email": subject + "@example.invalid", "email_verified": true,
                                     "aud": fault == .badAudience ? "other-client" : registration,
                                     "iat": now, "exp": now + 3600,
                                     "nonce": fault == .badNonce ? "different-nonce" : query["nonce"]!]
        let id = try (fault == .badSignature ? otherKey : signingKey).sign(claims)
        if !allowsSharing { return ["scope": "openid profile email", "id_token": id] }
        return ["access_token": "access-0", "refresh_token": "refresh-0", "token_type": "Bearer",
                "expires_in": tokenLifetime, "scope": query["scope"]!, "id_token": id]
    }

    func respond(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let url = request.url!
        precondition(url.scheme == "https" && url.host == "auth.openai.com")
        var status = 200
        let body: [String: Any]
        if url.path == "/.well-known/openid-configuration" {
            body = ["issuer": issuer, "authorization_endpoint": issuer + "/oauth/authorize",
                    "token_endpoint": issuer + "/oauth/token", "jwks_uri": issuer + "/oauth/jwks",
                    "revocation_endpoint": issuer + "/oauth/revoke",
                    "id_token_signing_alg_values_supported": ["RS256"], "code_challenge_methods_supported": ["S256"]]
        } else if url.path == "/oauth/jwks" {
            body = ["keys": [signingKey.jwk]]
        } else if url.path == "/oauth/token" {
            precondition(request.httpMethod == "POST")
            let params = form(request)
            precondition(params["client_id"] == registration && params["client_secret"] == nil)
            precondition(params["resource"] == "https://api.openai.com/v1")
            if params["grant_type"] == "authorization_code" {
                codeExchanges += 1
                precondition(params["redirect_uri"] == redirect.absoluteString && params["code"] == "test/code+42")
                let verifier = params["code_verifier"]!
                precondition(base64URL(Data(SHA256.hash(data: Data(verifier.utf8)))) == query["code_challenge"])
                body = try tokenResponse()
            } else {
                precondition(params["grant_type"] == "refresh_token")
                let previous = refreshTokens.count
                precondition(params["refresh_token"] == "refresh-\(previous)")
                refreshTokens.append(params["refresh_token"]!)
                if let onRefresh {
                    await withCheckedContinuation { continuation in
                        finishRefresh = continuation
                        onRefresh()
                    }
                } else {
                    // Suspend so multiple callers can encounter the same expired session.
                    try await Task.sleep(for: .milliseconds(30))
                }
                if rejectsRefresh {
                    status = 400
                    body = ["error": "invalid_grant"]
                } else {
                    body = ["access_token": "access-\(previous + 1)", "refresh_token": "refresh-\(previous + 1)",
                            "token_type": "Bearer", "expires_in": tokenLifetime, "scope": query["scope"]!]
                }
            }
        } else if url.path == "/oauth/revoke" {
            precondition(request.httpMethod == "POST")
            revocations.append(form(request))
            body = [:]
        } else {
            preconditionFailure("Unexpected OAuth endpoint: \(url.path)")
        }
        return (try JSONSerialization.data(withJSONObject: body),
                HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }

    func client() -> ChatGPTAuth {
        ChatGPTAuth(vault: vault, send: { try await self.respond($0) }, authorize: { try self.browser($0) })
    }
}

@main @MainActor
enum ChatGPTAuthChecks {
    static func main() async throws {
        try await rejectedCallbacksAndIdentities()
        try await profilesAndConsent()
        try await rotatingRefresh()
        try await disconnectDuringRefresh()
        try await invalidRefresh()
        print("ChatGPT OAuth 등록·PKCE·서명된 신원·동의·프로필 전환·토큰 갱신과 해제 검증 통과")
    }

    private static func rejectedCallbacksAndIdentities() async throws {
        let server = AuthorizationServer()
        let auth = server.client()
        for fault in AuthorizationServer.Fault.allCases {
            let exchanges = server.codeExchanges
            server.fault = fault
            do {
                try await auth.connect(profileID: nil, requestSharing: false)
                fatalError("Invalid response accepted: \(fault)")
            } catch ChatGPTAuthError.callback {
                precondition([.badState, .differentPort, .repeatedCode].contains(fault))
                precondition(server.codeExchanges == exchanges)
            } catch ChatGPTAuthError.identity {
                precondition([.badIssuer, .badNonce, .badAudience, .badSignature].contains(fault))
                precondition(server.codeExchanges == exchanges + 1)
            }
            let records = try auth.profiles()
            let selected = try auth.activeProfile()
            precondition(selected == nil && records.allSatisfy { !$0.signedIn })
        }
    }

    private static func profilesAndConsent() async throws {
        let server = AuthorizationServer()
        let auth = server.client()
        server.allowsSharing = false
        try await auth.connect(profileID: nil, requestSharing: false)
        let first = try auth.activeProfile()!
        precondition(first.id == server.registration && first.label.contains("user-a@example.invalid"))
        precondition(first.signedIn && !first.sharing)
        precondition(server.query["client_id"] == "dynamic_agent_client" && server.query["agent_name_hint"] == "MyKG")
        let installation = server.query["ext_agent_host_id"]
        do { _ = try await auth.accessToken(for: server.registration); fatalError("Identity-only grant used for inference") }
        catch ChatGPTAuthError.sharing {}

        server.allowsSharing = true
        try await auth.connect(profileID: first.id, requestSharing: true)
        precondition(server.query["prompt"] == "consent" && server.query["id_token_hint"]?.isEmpty == false)
        precondition(server.query["login_hint"] == "user-a@example.invalid")
        let authorized = try auth.activeProfile()!
        precondition(authorized.id == first.id && authorized.sharing)

        server.registration = "profile-b"
        server.subject = "user-b"
        try await auth.connect(profileID: nil, requestSharing: false)
        let second = try auth.activeProfile()!
        precondition(second.id != first.id && second.label.contains("user-b@example.invalid"))
        precondition(server.query["ext_agent_host_id"] == installation)
        let reopened = server.client()
        let all = try reopened.profiles()
        precondition(Set(all.map(\.id)) == [first.id, second.id])
        try reopened.selectProfile(first.id)
        let restored = try auth.activeProfile()
        precondition(restored == authorized)
        do { _ = try await reopened.accessToken(for: second.id); fatalError("Wrong profile token returned") }
        catch ChatGPTAuthError.disconnected {}
        do { try await reopened.disconnect(profileID: second.id); fatalError("Wrong profile disconnected") }
        catch ChatGPTAuthError.disconnected {}
        precondition(server.revocations.isEmpty)

        // Reconnecting a registered client cannot replace its already verified subject.
        server.registration = first.id
        do { try await reopened.connect(profileID: first.id, requestSharing: false); fatalError("Subject changed") }
        catch ChatGPTAuthError.identity {}
        let unchanged = try reopened.activeProfile()
        precondition(unchanged == authorized)
    }

    private static func rotatingRefresh() async throws {
        let server = AuthorizationServer()
        server.tokenLifetime = 10
        let auth = server.client()
        try await auth.connect(profileID: nil, requestSharing: false)
        async let first = auth.accessToken(for: server.registration)
        async let second = auth.accessToken(for: server.registration)
        let pair = try await [first, second]
        precondition(pair == ["access-1", "access-1"] && server.refreshTokens == ["refresh-0"])

        server.tokenLifetime = 3600
        let reopened = server.client()
        let renewed = try await reopened.accessToken(for: server.registration)
        let cached = try await reopened.accessToken(for: server.registration)
        precondition(renewed == "access-2" && cached == renewed)
        precondition(server.refreshTokens == ["refresh-0", "refresh-1"])
        try await reopened.disconnect(profileID: server.registration)
        precondition(server.revocations == [["token": "refresh-2", "token_type_hint": "refresh_token", "client_id": server.registration]])
        let retained = try auth.profiles()
        precondition(retained.count == 1 && retained[0].id == server.registration && !retained[0].signedIn)
        do { _ = try await auth.accessToken(for: server.registration); fatalError("Revoked grant reused") }
        catch ChatGPTAuthError.disconnected {}
    }

    private static func invalidRefresh() async throws {
        let server = AuthorizationServer()
        server.tokenLifetime = 10
        let auth = server.client()
        try await auth.connect(profileID: nil, requestSharing: false)
        server.rejectsRefresh = true
        do { _ = try await auth.accessToken(for: server.registration); fatalError("Rejected refresh grant accepted") }
        catch ChatGPTAuthError.disconnected {}
        let restored = try server.client().activeProfile()
        precondition(restored?.signedIn == false)
    }

    private static func disconnectDuringRefresh() async throws {
        let server = AuthorizationServer()
        server.tokenLifetime = 10
        let auth = server.client()
        try await auth.connect(profileID: nil, requestSharing: false)
        let fetching = Task { try await auth.accessToken(for: server.registration) }
        await withCheckedContinuation { started in server.onRefresh = { started.resume() } }
        let disconnecting = Task {
            // Release the pending refresh once disconnect has had a chance to start.
            Task { @MainActor in server.finishRefresh?.resume() }
            try await auth.disconnect(profileID: server.registration)
        }
        try await disconnecting.value
        _ = await fetching.result
        precondition(server.revocations.last?["token"] == "refresh-1")
        let profile = try server.client().activeProfile()
        precondition(profile?.signedIn == false)
    }
}
